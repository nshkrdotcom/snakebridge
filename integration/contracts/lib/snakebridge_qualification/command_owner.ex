defmodule SnakeBridge.Qualification.CommandOwner do
  @moduledoc false
  alias SnakeBridge.Qualification.CommandLane

  # One finite command owner per build step. The caller's original end also
  # covers Port.open; a late OS acquisition is cleanup-only. Closing a Port is
  # recorded as an I/O disposition, never as child or descendant cessation.
  def run(executable, args, opts \\ []) do
    started = System.monotonic_time(:millisecond)
    if Process.get({__MODULE__, :unresolved}),
      do: raise("command owner retains unresolved native work; no new build command is admitted")
    timeout = Keyword.get(opts, :timeout, 1_800_000)
    limit = Keyword.get(opts, :max_output, 16_777_216)
    unless is_integer(timeout) and timeout in 1..7_200_000 and
             is_integer(limit) and limit in 1..16_777_216,
      do: raise(ArgumentError, "invalid finite command limits")
    executable = System.find_executable(executable) || raise(ArgumentError, "command executable unavailable")
    cwd = Path.expand(Keyword.fetch!(opts, :cd))
    audit = Path.expand(Keyword.fetch!(opts, :audit))
    unless is_list(args) and length(args) <= 256 and
             Enum.all?(args, &(is_binary(&1) and byte_size(&1) <= 32_768 and not String.contains?(&1, <<0>>))) and
             Enum.sum(Enum.map(args, &byte_size/1)) <= 1_048_576,
      do: raise(ArgumentError, "invalid bounded command arguments")
    env = Keyword.get(opts, :env, [])
    unless is_list(env) and length(env) <= 256 and Enum.all?(env, fn
             {key, value} when is_binary(key) and (is_binary(value) or is_nil(value)) ->
               byte_size(key) in 1..256 and not String.contains?(key, [<<0>>, "="]) and
                 (is_nil(value) or (byte_size(value) <= 32_768 and not String.contains?(value, <<0>>)))
             _ -> false
           end), do: raise(ArgumentError, "invalid child environment")
    File.mkdir_p!(audit)
    id = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    deadline = min(started + timeout, Keyword.get(opts, :deadline, started + timeout))
    :ok = CommandLane.ensure_admission!(deadline)
    base = %{schema: "snakebridge.qualification.command/2", command_id: id, executable: executable,
      executable_sha256: executable_digest!(executable), argv: args, cwd: cwd,
      creator_pid: System.pid(), environment: Map.new(env, fn {key, value} -> {key, if(is_nil(value), do: nil, else: digest(value))} end),
      original_deadline_ms: deadline, started_ms: started, output_limit: limit,
      root_exit_observed: false, descendant_cessation: "not_asserted"}
    write!(audit, id <> ".intent.json", Map.put(base, :state, "acquisition_pending"))
    lease = CommandLane.reserve!(:command, %{command_id: id, audit: audit, executable: executable}, deadline)
    parent = self()
    ref = make_ref()
    {owner, monitor} = spawn_monitor(fn ->
      Process.flag(:trap_exit, true)
      :ok = CommandLane.register!(lease)
      Process.put({__MODULE__, :lease}, lease)
      Process.put({__MODULE__, :requester}, {parent, ref})
      caller = Process.monitor(parent)
      result = acquire(executable, args, cwd, env, deadline, limit, parent, ref,
        caller, Keyword.get(opts, :observer), base, audit)
      result = if executable_digest!(executable) == base.executable_sha256,
        do: result, else: Map.put(result, :state, "executable_changed")
      check = Keyword.get(opts, :retirement_check, fn _ -> :ok end)
      true = is_function(check, 1)
      native_retired = result.root_exit_observed and result.output_complete and check.(result) == :ok
      result = Map.put(result, :native_retirement_verified, native_retired)
      output = result.output
      File.write!(Path.join(audit, id <> ".output"), output, [:binary, :exclusive, :sync])
      record = base |> Map.merge(Map.delete(result, :output))
        |> Map.put(:elapsed_ms, System.monotonic_time(:millisecond) - started)
        |> Map.put(:output_bytes, byte_size(output)) |> Map.put(:output_sha256, digest(output))
        |> Map.put(:output_path, Path.join(audit, id <> ".output"))
      write!(audit, id <> ".final.json", record)
      CommandLane.completed(lease, native_retired, Map.take(record, [:command_id, :os_pid, :root_exit_observed, :output_complete, :exit_status, :native_retirement_verified]))
      Process.demonitor(caller, [:flush])
      send(parent, {ref, :result, Map.put(record, :output, output)})
    end)
    result = await(owner, monitor, ref, deadline, base, audit, nil, nil)
    if result.root_exit_observed and result.output_complete and result.owner_down_observed and
         Map.get(result, :native_retirement_verified, false) do
      :ok = CommandLane.join!(lease, deadline)
    else
      CommandLane.fence(lease, "logical_or_native_completion_unresolved")
    end
    result
  end

  def run!(executable, args, opts \\ []) do
    result = run(executable, args, opts)
    unless result.state == "exited" and result.exit_status == 0 and result.output_complete and
             result.root_exit_observed and result.owner_down_observed and result.native_retirement_verified,
      do: raise("native build command failed (#{result.state}); retain command #{result.command_id} and its original resources")
    result
  end

  defp acquire(executable, args, cwd, env, deadline, limit, parent, ref, caller, observer, base, audit) do
    if System.monotonic_time(:millisecond) >= deadline or not Process.alive?(parent) do
      outcome("expired_or_caller_down_before_acquisition", nil, [], nil, false)
    else
      case open(executable, args, cwd, env) do
        {:ok, port} -> acquired(port, deadline, limit, parent, ref, caller, observer, base, audit)
        :failed -> outcome("acquisition_failed", nil, [], nil, false)
      end
    end
  end

  defp open(executable, args, cwd, env) do
    platform = if match?({:win32, _}, :os.type()), do: [:overlapped_io], else: []
    port = Port.open({:spawn_executable, String.to_charlist(executable)}, platform ++
      [:binary, :exit_status, :eof, :use_stdio, :stderr_to_stdout, :hide,
       args: Enum.map(args, &String.to_charlist/1), cd: String.to_charlist(cwd),
       env: Enum.map(env, fn {k, v} -> {String.to_charlist(k), if(is_nil(v), do: false, else: String.to_charlist(v))} end)])
    {:ok, port}
  rescue
    _ -> :failed
  end

  defp acquired(port, deadline, limit, parent, ref, caller, observer, base, audit) do
    Process.put({__MODULE__, :os_pid}, nil)
    try do
      os_pid = case Port.info(port, :os_pid) do {:os_pid, pid} -> pid; _ -> nil end
      Process.put({__MODULE__, :os_pid}, os_pid)
      CommandLane.acquired(Process.get({__MODULE__, :lease}), os_pid)
      send(parent, {ref, :acquired, os_pid})
      if is_pid(observer), do: send(observer, {:snakebridge_qualification_command, ref, :acquired, self(), os_pid})
      write!(audit, base.command_id <> ".acquired.json",
        Map.merge(base, %{state: "acquired", os_pid: os_pid, root_exit_observed: false}))
      collect(port, deadline, limit, caller, ref, observer, os_pid, [], 0, nil, false)
    catch
      _kind, _reason ->
        os_pid = Process.get({__MODULE__, :os_pid})
        notify_retiring("owner_io_failed", os_pid)
        retire(port, limit, caller, ref, os_pid, [], 0, nil, false, "owner_io_failed")
    after
      # This executes only after original root exit and EOF were observed.
      # A caller result or a cancelled Port wait never releases the Port.
      close(port)
    end
  end

  defp collect(_port, deadline, _limit, _caller, _ref, _observer, pid, chunks, _size, code, true)
       when is_integer(code), do: outcome(
         if(System.monotonic_time(:millisecond) < deadline, do: "exited", else: "deadline"), pid, chunks, code, true)
  defp collect(port, deadline, limit, caller, ref, observer, pid, chunks, size, code, eof) do
    if System.monotonic_time(:millisecond) >= deadline do
      notify_retiring("deadline", pid)
      retire(port, limit, caller, ref, pid, chunks, size, code, eof, "deadline")
    else
      receive do
        {^port, {:data, bytes}} ->
          if size + byte_size(bytes) <= limit do
            if size == 0 and is_pid(observer), do: send(observer, {:snakebridge_qualification_command, ref, :first_output})
            collect(port, deadline, limit, caller, ref, observer, pid, [bytes | chunks],
              size + byte_size(bytes), code, eof)
          else
            notify_retiring("output_limit", pid)
            retire(port, limit, caller, ref, pid, chunks, size, code, eof, "output_limit")
          end
        {^port, :eof} ->
          collect(port, deadline, limit, caller, ref, observer, pid, chunks, size, code, true)
        {^port, {:exit_status, status}} ->
          collect(port, deadline, limit, caller, ref, observer, pid, chunks, size, status, eof)
        {:EXIT, ^port, :normal} ->
          collect(port, deadline, limit, caller, ref, observer, pid, chunks, size, code, eof)
        {:EXIT, ^port, _} ->
          notify_retiring("port_failed", pid)
          retire(port, limit, caller, ref, pid, chunks, size, code, eof, "port_failed")
        {:DOWN, ^caller, :process, _, _} ->
          notify_retiring("caller_down", pid)
          retire(port, limit, caller, ref, pid, chunks, size, code, eof, "caller_down")
        {^ref, :cancel} ->
          notify_retiring("deadline", pid)
          retire(port, limit, caller, ref, pid, chunks, size, code, eof, "deadline")
      after
        max(deadline - System.monotonic_time(:millisecond), 0) ->
          notify_retiring("deadline", pid)
          retire(port, limit, caller, ref, pid, chunks, size, code, eof, "deadline")
      end
    end
  end

  defp notify_retiring(state, pid) do
    {parent, ref} = Process.get({__MODULE__, :requester})
    send(parent, {ref, :retiring, pid, state})
  end

  # No fresh timer or replacement owner. Keep the original Port, bounded output
  # and root identity while draining to actual EOF and exact exit status. The
  # logical caller is already returned/fenced and cannot receive a new result.
  defp retire(_port, _limit, _caller, _ref, pid, chunks, _size, code, true, state)
      when is_integer(code), do: outcome(state, pid, chunks, code, true)
  defp retire(port, limit, caller, ref, pid, chunks, size, code, eof, state) do
    receive do
      {^port, {:data, bytes}} ->
        accepted = min(byte_size(bytes), max(limit - size, 0))
        chunks = if accepted == 0, do: chunks, else: [binary_part(bytes, 0, accepted) | chunks]
        retire(port, limit, caller, ref, pid, chunks, size + accepted, code, eof, state)
      {^port, :eof} -> retire(port, limit, caller, ref, pid, chunks, size, code, true, state)
      {^port, {:exit_status, status}} -> retire(port, limit, caller, ref, pid, chunks, size, status, eof, state)
      {:EXIT, ^port, _} -> retire(port, limit, caller, ref, pid, chunks, size, code, eof, state)
      {:DOWN, ^caller, :process, _, _} -> retire(port, limit, caller, ref, pid, chunks, size, code, eof, state)
      {^ref, :cancel} -> retire(port, limit, caller, ref, pid, chunks, size, code, eof, state)
    end
  end

  defp outcome(state, pid, chunks, code, eof), do:
    %{state: state, os_pid: pid, output: chunks |> Enum.reverse() |> IO.iodata_to_binary(),
      exit_status: code, root_exit_observed: is_integer(code), output_complete: eof,
      cleanup: if(is_integer(code), do: "root_exit_observed", else: "unresolved_process; preserve original command identity")}

  defp await(owner, monitor, ref, deadline, base, audit, pid, result) do
    if System.monotonic_time(:millisecond) >= deadline do
      send(owner, {ref, :cancel})
      logical(base, audit, pid, "deadline", false)
    else
      await_observation(owner, monitor, ref, deadline, base, audit, pid, result)
    end
  end

  defp await_observation(owner, monitor, ref, deadline, base, audit, pid, result) do
    receive do
      {^ref, :acquired, observed} -> await(owner, monitor, ref, deadline, base, audit, observed, result)
      {^ref, :retiring, observed, state} -> logical(base, audit, observed, state, false)
      {^ref, :result, completed} -> await(owner, monitor, ref, deadline, base, audit, pid, completed)
      {:DOWN, ^monitor, :process, ^owner, :normal} when is_map(result) ->
        unless result.root_exit_observed, do: Process.put({__MODULE__, :unresolved}, base.command_id)
        retired = Map.put(result, :owner_down_observed, true)
        write!(audit, base.command_id <> ".owner-down.json", Map.delete(retired, :output))
        if System.monotonic_time(:millisecond) < deadline,
          do: retired, else: logical(base, audit, pid, "deadline", true)
      {:DOWN, ^monitor, :process, ^owner, _} ->
        logical(base, audit, pid, "owner_failed", true)
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        send(owner, {ref, :cancel})
        # Keep the original owner/monitor. Its later final receipt is separate;
        # it cannot change this returned logical deadline into a successful run.
        logical(base, audit, pid, "deadline", false)
    end
  end

  defp logical(base, audit, pid, state, down) do
    Process.put({__MODULE__, :unresolved}, base.command_id)
    record = base |> Map.merge(outcome(state, pid, [], nil, false))
      |> Map.put(:owner_down_observed, down)
    write!(audit, base.command_id <> ".logical.json", Map.delete(record, :output))
    record
  end

  defp close(port) do
    Port.close(port)
  rescue
    ArgumentError -> :ok
  end
  defp write!(root, name, record), do: File.write!(Path.join(root, name), JSON.encode!(record), [:exclusive, :sync])
  defp executable_digest!(path) do
    %File.Stat{type: :regular, size: size} = File.stat!(path)
    unless size in 1..134_217_728, do: raise(ArgumentError, "executable size exceeds build bound")
    File.open!(path, [:read, :binary], fn io ->
      body = IO.binread(io, 134_217_729)
      unless is_binary(body) and byte_size(body) == size,
        do: raise(ArgumentError, "executable changed during inspection")
      digest(body)
    end)
  end
  defp digest(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
end
