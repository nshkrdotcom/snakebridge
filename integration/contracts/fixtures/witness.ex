defmodule ContractWitness do
  @moduledoc false
  alias SnakeBridge.Qualification.CommandLane

  def same_object?(fixture, left, right) do
    true = Path.type(left) == :absolute and Path.type(right) == :absolute
    port = open(fixture, ["same-object", left, right, "--await-receipt"], 64)

    try do
      result = line!(port, 5_000)
      true = result in ["same", "different"]
      acknowledge!(port)
      exit!(port, 5_000)
      result == "same"
    after
      close(port)
    end
  end

  def identity!(helper, pid) do
    pid = to_string(pid)
    true = Regex.match?(~r/\A[1-9][0-9]*\z/, pid)
    port = open(helper, ["vm-identity", pid, "--await-receipt"], 256)

    try do
      identity = line!(port, 5_000)
      true = Regex.match?(~r/\A(?:[0-9]+|[0-9a-f-]+:[0-9]+)\z/, identity)
      acknowledge!(port)
      exit!(port, 5_000)
      identity
    after
      close(port)
    end
  end

  # Four cumulative live/retiring/unresolved helper slots belong to this
  # caller. The 30-second end covers acquisition and every interactive phase.
  # A receipt, cancellation request or closed Port cannot free one of them.
  def open(exe, args, limit) do
    :ok = CommandLane.ensure_admission!()
    slots = Process.get({__MODULE__, :slots}, %{})
    true = map_size(slots) < 4 and limit in 1..4096 and length(args) <= 16
    true = Enum.all?(args, &(is_binary(&1) and byte_size(&1) <= 4096))
    ending = System.monotonic_time(:millisecond) + 30_000
    id = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    audit = Path.join(System.tmp_dir!(), "snakebridge-witness-" <> id)
    File.mkdir!(audit)
    executable = Path.expand(exe)
    %{type: :regular, size: size} = File.stat!(executable)
    true = size in 1..134_217_728
    hash = File.open!(executable, [:read, :binary], fn io ->
      bytes = IO.binread(io, 134_217_729)
      true = byte_size(bytes) == size
      :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
    end)
    base = %{schema: "snakebridge.native-witness/1", id: id, executable: executable,
      executable_sha256: hash, argv: args, original_deadline_ms: ending,
      caller_pid: System.pid(), descendant_cessation: "not_asserted"}
    record!(audit, "intent", Map.put(base, :state, "acquisition_pending"))
    lease = CommandLane.reserve!(:witness, %{command_id: id, audit: audit, executable: executable}, ending)
    caller = self()
    token = make_ref()
    {owner, monitor} = spawn_monitor(fn ->
      :ok = CommandLane.register!(lease)
      Process.put({__MODULE__, :lease}, lease)
      own(caller, token, executable, args, limit, ending, audit, base)
    end)
    witness = %{owner: owner, monitor: monitor, token: token, ending: ending, audit: audit, lease: lease}
    Process.put({__MODULE__, :slots}, Map.put(slots, token, witness))
    receive do
      {^token, :acquired, os_pid} ->
        if System.monotonic_time(:millisecond) >= ending, do: fail!(witness, "acquisition exceeded original end")
        Map.put(witness, :os_pid, os_pid)
      {^token, :failed, reason} -> fail!(witness, "native acquisition failed: #{reason}")
      {:DOWN, ^monitor, :process, ^owner, reason} -> fail!(witness, "native owner failed: #{inspect(reason)}")
    after
      max(ending - System.monotonic_time(:millisecond), 0) -> fail!(witness, "native acquisition deadline")
    end
  end

  def line!(%{token: token} = witness, timeout) do
    ending = min(witness.ending, System.monotonic_time(:millisecond) + timeout)
    if System.monotonic_time(:millisecond) >= ending, do: fail!(witness, "original witness end elapsed")
    receive do
      {^token, :line, line} ->
        if System.monotonic_time(:millisecond) >= ending, do: fail!(witness, "late native witness line")
        String.trim_trailing(line, "\r")
      {^token, :failed, reason} -> fail!(witness, "native witness failed: #{reason}")
      {^token, :final, _} -> fail!(witness, "native witness exited before its expected event")
    after
      max(ending - System.monotonic_time(:millisecond), 0) -> fail!(witness, "native witness response deadline")
    end
  end

  def acknowledge!(%{token: token, owner: owner} = witness) do
    query = make_ref()
    ending = min(witness.ending, System.monotonic_time(:millisecond) + 1000)
    if System.monotonic_time(:millisecond) >= ending, do: fail!(witness, "original witness input end elapsed")
    send(owner, {token, :acknowledge, self(), query, ending})
    receive do
      {^query, :accepted} ->
        if System.monotonic_time(:millisecond) >= ending, do: fail!(witness, "late witness input acceptance")
        :ok
      {^token, :failed, reason} -> fail!(witness, "native witness input failed: #{reason}")
    after
      max(ending - System.monotonic_time(:millisecond), 0) -> fail!(witness, "native witness input deadline")
    end
  end

  def exit!(%{token: token, owner: owner, monitor: monitor} = witness, timeout) do
    ending = min(witness.ending, System.monotonic_time(:millisecond) + timeout)
    receive do
      {^token, :final, %{state: "exited", root_exit_observed: true, output_complete: true}} ->
        receive do
          {:DOWN, ^monitor, :process, ^owner, :normal} ->
            if System.monotonic_time(:millisecond) >= ending, do: fail!(witness, "late native owner retirement")
            :ok = CommandLane.join!(witness.lease, ending)
            slots = Process.get({__MODULE__, :slots}, %{})
            Process.put({__MODULE__, :slots}, Map.delete(slots, token))
            record!(witness.audit, "owner-down", %{root_exit_observed: true, output_complete: true, owner_down_observed: true})
            :ok
        after
          max(ending - System.monotonic_time(:millisecond), 0) -> fail!(witness, "native owner retirement deadline")
        end
      {^token, :failed, reason} -> fail!(witness, "native witness failed: #{reason}")
    after
      max(ending - System.monotonic_time(:millisecond), 0) -> fail!(witness, "native witness exit deadline")
    end
  end

  def close(%{token: token, owner: owner, lease: lease}) do
    # A successful exit! already observed both root exit/EOF and owner DOWN.
    # Otherwise cancellation leaves this exact original slot charged.
    if Map.has_key?(Process.get({__MODULE__, :slots}, %{}), token) do
      CommandLane.fence(lease, "witness_cancel_without_original_retirement")
      send(owner, {token, :cancel})
    end
    :ok
  end

  defp fail!(witness, message) do
    close(witness)
    raise "#{message}; original helper remains charged, retain #{witness.audit}"
  end

  defp own(caller, token, executable, args, limit, ending, audit, base) do
    Process.flag(:trap_exit, true)
    monitor = Process.monitor(caller)
    if System.monotonic_time(:millisecond) >= ending or not Process.alive?(caller) do
      record!(audit, "final", Map.merge(base, %{state: "expired_before_acquisition", root_exit_observed: false}))
    else
      platform = if match?({:win32, _}, :os.type()), do: [:overlapped_io], else: []
      port = Port.open({:spawn_executable, String.to_charlist(executable)}, platform ++
        [:binary, :hide, :use_stdio, :exit_status, :eof, {:line, limit}, {:args, Enum.map(args, &String.to_charlist/1)}])
      Process.put({__MODULE__, :os_pid}, nil)
      result = try do
        os_pid = case Port.info(port, :os_pid) do {:os_pid, pid} -> pid; _ -> nil end
        Process.put({__MODULE__, :os_pid}, os_pid)
        CommandLane.acquired(Process.get({__MODULE__, :lease}), os_pid)
        send(caller, {token, :acquired, os_pid})
        record!(audit, "acquired", Map.merge(base, %{state: "acquired", os_pid: os_pid}))
        collect(port, caller, monitor, token, ending, limit, 0, 0, nil, false)
      catch
        _kind, _reason -> retire(port, caller, monitor, token, nil, false, "owner_io_failed")
      after
        # Every acquired branch waits for both original root exit and EOF.
        # Port.close is only descriptor disposal after those observations.
        try do Port.close(port) rescue ArgumentError -> :ok end
      end
      os_pid = Process.get({__MODULE__, :os_pid})
      record!(audit, "final", Map.merge(base, Map.put(result, :os_pid, os_pid)))
      CommandLane.completed(Process.get({__MODULE__, :lease}),
        result.root_exit_observed and result.output_complete, Map.put(result, :os_pid, os_pid))
      send(caller, {token, :final, result})
      if result.state != "exited", do: send(caller, {token, :failed, result.state})
    end
  rescue
    _error -> send(caller, {token, :failed, "owner_failed"})
  end

  defp collect(_port, _caller, _monitor, _token, ending, _limit, _count, _bytes, code, true) when is_integer(code) do
    %{state: if(code == 0 and System.monotonic_time(:millisecond) < ending, do: "exited", else: "failed_or_late_exit"),
      root_exit_observed: true, exit_status: code, output_complete: true}
  end
  defp collect(port, caller, monitor, token, ending, limit, count, bytes, code, eof) do
    if System.monotonic_time(:millisecond) >= ending do
      retire(port, caller, monitor, token, code, eof, "deadline")
    else
      receive do
        {^port, {:data, {:eol, line}}} when count < 32 and byte_size(line) <= limit and bytes + byte_size(line) <= 8192 ->
          send(caller, {token, :line, line})
          collect(port, caller, monitor, token, ending, limit, count + 1, bytes + byte_size(line), code, eof)
        {^port, :eof} -> collect(port, caller, monitor, token, ending, limit, count, bytes, code, true)
        {^port, {:exit_status, status}} -> collect(port, caller, monitor, token, ending, limit, count, bytes, status, eof)
        {:EXIT, ^port, :normal} -> collect(port, caller, monitor, token, ending, limit, count, bytes, code, eof)
        {^token, :acknowledge, ^caller, query, request_end} when is_integer(request_end) ->
          input_end = min(ending, request_end)
          if System.monotonic_time(:millisecond) < input_end and Port.command(port, <<1>>, [:nosuspend]) and
              System.monotonic_time(:millisecond) < input_end do
            send(caller, {query, :accepted})
            collect(port, caller, monitor, token, ending, limit, count, bytes, code, eof)
          else
            retire(port, caller, monitor, token, code, eof, "input_busy_or_expired")
          end
        {^token, :cancel} -> retire(port, caller, monitor, token, code, eof, "cancelled")
        {:DOWN, ^monitor, :process, ^caller, _} -> retire(port, caller, monitor, token, code, eof, "caller_down")
        {^port, _} -> retire(port, caller, monitor, token, code, eof, "invalid_or_over_limit")
        {:EXIT, ^port, _} -> retire(port, caller, monitor, token, code, eof, "port_failed")
      after
        max(ending - System.monotonic_time(:millisecond), 0) ->
          retire(port, caller, monitor, token, code, eof, "deadline")
      end
    end
  end

  defp retire(port, caller, monitor, token, code, eof, state) do
    send(caller, {token, :failed, state})
    drain_original(port, monitor, token, code, eof, state)
  end

  defp drain_original(_port, _monitor, _token, code, true, state) when is_integer(code), do:
    %{state: state, root_exit_observed: true, exit_status: code, output_complete: true}
  defp drain_original(port, monitor, token, code, eof, state) do
    receive do
      {^port, {:exit_status, status}} -> drain_original(port, monitor, token, status, eof, state)
      {^port, :eof} -> drain_original(port, monitor, token, code, true, state)
      {^port, _} -> drain_original(port, monitor, token, code, eof, state)
      {:EXIT, ^port, _} -> drain_original(port, monitor, token, code, eof, state)
      {:DOWN, ^monitor, :process, _, _} -> drain_original(port, monitor, token, code, eof, state)
      {^token, :cancel} -> drain_original(port, monitor, token, code, eof, state)
      {^token, :acknowledge, sender, query, _} ->
        send(sender, {query, :refused})
        drain_original(port, monitor, token, code, eof, state)
    end
  end

  defp record!(audit, name, record), do: File.write!(Path.join(audit, name <> ".json"), JSON.encode!(record), [:exclusive, :sync])
end
