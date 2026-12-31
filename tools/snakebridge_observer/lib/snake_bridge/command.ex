defmodule SnakeBridge.Observer.Command do
  @moduledoc "Finite authoring command ownership with retained acquisition, output and retirement evidence."
  alias SnakeBridge.Observer.{CommandOwner, CommandLane}
  @helper Path.expand("../../priv/commands/capture_command.py", __DIR__)
  @external_resource @helper
  @maximum 8_388_608

  @doc "Set explicit author-time tool routes and the retained command directory for this caller."
  def configure!(options) do
    ensure_admission!()
    true = Keyword.keyword?(options) and Keyword.keys(options) -- ~w(audit python cargo rustc)a == []
    for {name, path} <- options do
      true = is_binary(path) and Path.type(path) == :absolute and byte_size(path) <= 4096
      if name != :audit, do: true = File.regular?(path)
    end
    Process.put({__MODULE__, :configuration}, Map.new(options))
    if options[:audit], do: audit!(audit: options[:audit])
    :ok
  end

  @doc "Capture a bounded ordinary tool. A logical failure never retires an unresolved native owner."
  def capture!(executable, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 180_000)
    ending = min(System.monotonic_time(:millisecond) + timeout, Keyword.get(opts, :deadline, System.monotonic_time(:millisecond) + timeout))
    ensure_admission!(ending)
    {executable, args} = executable!(executable, args)
    result = CommandOwner.run(executable, args,
      cd: Path.expand(Keyword.get(opts, :cd, File.cwd!())), audit: audit!(opts),
      timeout: timeout, deadline: ending,
      max_output: Keyword.get(opts, :max_output, 16_777_216),
      env: environment(opts), retirement_check: Keyword.get(opts, :retirement_check, fn _ -> :ok end))
    unless result.state == "exited" and result.exit_status == 0 and
        result.root_exit_observed and result.output_complete and result.owner_down_observed and result.native_retirement_verified,
      do: raise(ArgumentError,
        "authoring command failed (#{result.state}); retain #{result.command_id} in #{audit!(opts)}")
    result
  end

  @doc "Capture Cargo's machine stdout and diagnostics in independent, finite channels."
  def machine!(executable, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 600_000)
    ending = System.monotonic_time(:millisecond) + timeout
    ensure_admission!(ending)
    limit = Keyword.get(opts, :max_output, @maximum)
    true = timeout in 1..600_000 and limit in 1..@maximum
    {executable, args} = executable!(executable, args)
    python = Keyword.get(opts, :python) || configuration()[:python] ||
      System.find_executable(if(match?({:win32, _}, :os.type()), do: "python.exe", else: "python3.13")) ||
      raise(ArgumentError, "actual Python 3.13 executable required for bounded Cargo channels")
    audit = audit!(opts)
    id = "machine-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    path = fn suffix -> Path.join(audit, id <> suffix) end
    directory = Path.expand(Keyword.get(opts, :cd, File.cwd!()))
    helper = bytes!(@helper, 1_048_576)
    input = %{"schema" => "snake.packages.command/1", "executable" => executable,
      "args" => args, "cwd" => directory, "environment" => Map.new(environment(opts)),
      "timeout_ms" => timeout, "limit" => limit, "stdout" => path.(".stdout"),
      "stderr" => path.(".stderr"), "receipt" => path.(".result.json")}
    encoded = JSON.encode!(input)
    true = byte_size(encoded) <= 65_536
    File.write!(path.(".input.json"), encoded, [:exclusive, :sync])
    Process.put({__MODULE__, :child_retired}, false)
    try do
      # The outer owner uses the same original total end. Acquisition does not
      # add a grace interval in which a late child can become a successful run.
      outer = capture!(python, ["-I", "-B", @helper, path.(".input.json")],
        cd: directory, audit: audit, timeout: timeout, deadline: ending, max_output: 65_536,
        retirement_check: fn owner ->
          child = path.(".result.json") |> bytes!(65_536) |> decode!()
          true = Enum.sort(Map.keys(child)) == ~w(acquisition_intent attempt channels descendant_cessation elapsed_ms executable_sha256 exit failure input_sha256 original_timeout_ms os_pid owner_pid root_exit_observed schema state)
          true = child["schema"] == "snake.packages.command-result/1" and child["input_sha256"] == sha(encoded)
          true = child["owner_pid"] == owner.os_pid and child["root_exit_observed"] == true
          true = is_integer(child["exit"]) and is_integer(child["os_pid"]) and child["os_pid"] > 0
          true = child["acquisition_intent"] == path.(".result.json.acquisition-intent.json")
          true = child["original_timeout_ms"] == timeout and bytes!(@helper, 1_048_576) == helper
          :ok
        end)
      body = bytes!(path.(".result.json"), 65_536)
      receipt = decode!(body)
      true = receipt["schema"] == "snake.packages.command-result/1"
      true = receipt["input_sha256"] == sha(encoded) and bytes!(@helper, 1_048_576) == helper
      if receipt["root_exit_observed"] == true and is_integer(receipt["exit"]),
        do: Process.put({__MODULE__, :child_retired}, true)
      true = receipt["state"] == "exited" and receipt["exit"] == 0 and receipt["root_exit_observed"] == true
      channels = Map.new(~w(stdout stderr), fn name ->
        data = bytes!(path.("." <> name), limit)
        commitment = receipt["channels"][name]
        true = commitment["path"] == path.("." <> name) and
          commitment["bytes"] == byte_size(data) and commitment["sha256"] == sha(data)
        {name, data}
      end)
      join = %{"schema" => "snakebridge.observer.machine/1", "helper_sha256" => sha(helper),
        "input_sha256" => sha(encoded), "result_sha256" => sha(body), "child" => receipt,
        "helper_owner" => Map.delete(outer, :output)}
      File.write!(path.(".join.json"), JSON.encode!(join), [:exclusive, :sync])
      %{output: channels["stdout"], stderr: channels["stderr"], command_id: id,
        exit_status: 0, root_exit_observed: true, owner_down_observed: true,
        output_complete: true, receipt: path.(".join.json")}
    catch
      kind, reason ->
        unless Process.get({__MODULE__, :child_retired}),
          do: Process.put({__MODULE__, :unresolved}, %{id: id, input: path.(".input.json")})
        :erlang.raise(kind, reason, __STACKTRACE__)
    after
      Process.delete({__MODULE__, :child_retired})
    end
  end

  defp ensure_admission!(ending \\ System.monotonic_time(:millisecond) + 1000) do
    :ok = CommandLane.ensure_admission!(ending)
    if Process.get({__MODULE__, :unresolved}) or Process.get({CommandOwner, :unresolved}),
      do: raise(ArgumentError, "original authoring tool remains unresolved; no new command admitted")
  end

  defp executable!(tool, args) do
    tool = case tool do
      "cargo" -> configuration()[:cargo] || tool
      "rustc" -> configuration()[:rustc] || tool
      _ -> tool
    end
    path = System.find_executable(tool) || raise(ArgumentError, "missing authoring tool #{tool}")
    unless is_list(args) and length(args) <= 128 and Enum.all?(args,
      &(is_binary(&1) and byte_size(&1) <= 8192 and not String.contains?(&1, <<0>>))),
      do: raise(ArgumentError, "invalid finite authoring arguments")
    if match?({:win32, _}, :os.type()) and String.downcase(Path.extname(path)) in ~w(.bat .cmd) do
      for value <- [path | args] do
        if String.contains?(value, ["\"", "%", "!", "^", "&", "|", "<", ">", "\r", "\n"]),
          do: raise(ArgumentError, "Windows command-script input contains metacharacters")
      end
      script = "\"" <> Enum.map_join([path | args], " ", &("\"" <> &1 <> "\"")) <> "\""
      true = byte_size(script) <= 8191
      {System.find_executable("cmd.exe") || raise(ArgumentError, "Windows command processor missing"),
        ["/D", "/S", "/C", script]}
    else
      {Path.expand(path), args}
    end
  end

  defp audit!(opts) do
    path = Keyword.get(opts, :audit) || configuration()[:audit] || Process.get({__MODULE__, :audit}) ||
      Path.join(System.tmp_dir!(), "snakebridge-authoring-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower))
    true = Path.type(path) == :absolute
    File.mkdir_p!(path)
    Process.put({__MODULE__, :audit}, Path.expand(path))
    path
  end

  defp configuration, do: Process.get({__MODULE__, :configuration}, %{})
  defp environment(opts) do
    routes = configuration()
    defaults = [{"PYTHONDONTWRITEBYTECODE", "1"}, {"RUSTUP_AUTO_INSTALL", "0"}] ++
      if(routes[:cargo], do: [{"CARGO", routes[:cargo]}], else: []) ++
      if(routes[:rustc], do: [{"RUSTC", routes[:rustc]}], else: [])
    Map.merge(Map.new(defaults), Map.new(Keyword.get(opts, :env, []))) |> Map.to_list()
  end

  defp bytes!(path, limit) do
    %{type: :regular, size: size} = File.lstat!(path)
    true = size <= limit
    File.open!(path, [:read, :binary], fn io ->
      bytes = case IO.binread(io, limit + 1) do :eof -> ""; bytes -> bytes end
      true = is_binary(bytes) and byte_size(bytes) == size
      bytes
    end)
  end

  defp decode!(bytes) do
    {value, _, ""} = :json.decode(bytes, nil, %{null: nil, object_start: fn _ -> %{} end,
      object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
      object_finish: fn object, acc -> {object, acc} end})
    value
  end
  defp sha(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
end
