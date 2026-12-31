defmodule SnakeBridge.Observer.NativeScope do
  @moduledoc "Closed original command-tree receipt validation inside the charged parent."
  alias SnakeBridge.Observer.{PythonImage, PythonOwnership}
  alias SnakeBridge.Observer.CommandOwner
  @helper Path.expand("../../priv/python/snakebridge_observe/native_owner.py", __DIR__)
  @external_resource @helper
  @clock "import os,time;os.write(1,(str(os.getpid())+' '+str(time.monotonic_ns())+'\\n').encode('ascii'))"

  @doc false
  def helper_source!, do: @helper

  @doc false
  def clock!(python_image, cwd, audit, timeout, ending) do
    true = digest(bytes!(python_image["path"], 536_870_912)) == python_image["sha256"]
    result = CommandOwner.run(python_image["path"], ["-I", "-S", "-B", "-c", @clock],
      cd: cwd, audit: audit, timeout: timeout, deadline: ending, max_output: 4096, env: [],
      retirement_check: fn original ->
        true = original.state != "executable_changed"
        true = digest(bytes!(python_image["path"], 536_870_912)) == python_image["sha256"]
        [_, pid, _time] = Regex.run(~r/\A([0-9]{1,19}) ([0-9]{1,19})\n\z/, original.output)
        true = String.to_integer(pid) == original.os_pid
        :ok
      end)
    true = complete?(result) and result.exit_status == 0
    [_, _pid, sample] = Regex.run(~r/\A([0-9]{1,19}) ([0-9]{1,19})\n\z/, result.output)
    native_end = String.to_integer(sample) +
      max(ending - System.monotonic_time(:millisecond), 0) * 1_000_000
    true = native_end in 1..9_223_372_036_854_775_807
    {native_end, Map.delete(result, :output)}
  end

  @doc false
  def run(executable, args, opts) do
    python = Keyword.fetch!(opts, :python)
    python_image = Keyword.fetch!(opts, :python_image)
    _ = PythonImage.verify!(python, python_image)
    true = Enum.all?(System.get_env(), fn {key, _} -> String.downcase(key) != "__pyvenv_launcher__" end)
    environment = Keyword.fetch!(opts, :env)
    true = length(environment) <= 32 and Enum.all?(environment, fn {key, value} ->
      is_binary(key) and byte_size(key) in 1..128 and not String.contains?(key, [<<0>>, "="]) and
        String.downcase(key) != "__pyvenv_launcher__" and
        (is_nil(value) or (is_binary(value) and byte_size(value) <= 32_768 and not String.contains?(value, <<0>>)))
    end)
    keys = Enum.map(environment, fn {key, _} -> if(match?({:win32, _}, :os.type()), do: String.downcase(key), else: key) end)
    true = length(keys) == length(Enum.uniq(keys))
    timeout = Keyword.fetch!(opts, :timeout)
    ending = Keyword.fetch!(opts, :deadline)
    cwd = Keyword.fetch!(opts, :cd)
    audit = Keyword.fetch!(opts, :audit)
    maximum = Keyword.fetch!(opts, :max_output)
    true = timeout in 1..600_000 and maximum in 1..16_777_216
    id = "scope-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    path = fn suffix -> Path.join(audit, id <> suffix) end
    selected = %{"path" => executable, "sha256" => digest(bytes!(executable, 536_870_912))}
    helper_sha = digest(bytes!(@helper, 262_144))
    {native_end, clock} = clock!(python_image, cwd, audit, timeout, ending)
    input = %{"schema" => "snake.native-scope.command/1", "executable" => selected,
      "python" => Map.take(python_image, ~w(path sha256)), "args" => args, "cwd" => cwd,
      "environment" => Map.new(environment), "timeout_ms" => timeout,
      "original_end_monotonic_ns" => native_end, "stdout" => path.(".stdout"),
      "stderr" => path.(".stderr"), "receipt" => path.(".result.json")}
    bytes = JSON.encode!(input)
    true = byte_size(bytes) <= 65_536
    File.write!(path.(".input.json"), bytes, [:exclusive, :sync])
    File.chmod!(path.(".input.json"), 0o600)
    outer = CommandOwner.run(python_image["path"], ["-I", "-S", "-B", @helper, path.(".input.json")],
      cd: cwd, audit: audit, timeout: timeout, deadline: ending, max_output: 65_536, env: [],
      retirement_check: fn original ->
        actual = verify!(path.(".input.json"), digest(bytes), original.os_pid)
        true = actual.input == input and digest(bytes!(@helper, 262_144)) == helper_sha
        _ = PythonImage.verify!(python, python_image)
        true = digest(bytes!(executable, 536_870_912)) == selected["sha256"]
        if actual.result["state"] == "exited" do
          channels = Enum.map(~w(stdout stderr), &actual.result[&1]["bytes"])
          if Keyword.get(opts, :separate, false),
            do: true = Enum.all?(channels, &(&1 <= maximum)),
            else: true = Enum.sum(channels) <= maximum
        end
        if callback = Keyword.get(opts, :retirement_check) do
          command = List.first(actual.ownership["commands"])
          target = command && command["target"]
          true = callback.(%{os_pid: if(target, do: target["os_pid"]), original_scope: actual}) == :ok
        end
        :ok
      end)
    unless complete?(outer), do: raise(ArgumentError,
      "native authoring scope remains unresolved; retain #{outer.command_id} in #{audit}")
    actual = verify!(path.(".input.json"), digest(bytes), outer.os_pid)
    commands = actual.ownership["commands"]
    command = List.first(commands)
    channels = if actual.result["state"] == "exited",
      do: Map.new(~w(stdout stderr), &{&1, bytes!(input[&1], 8_388_608)}), else: %{"stdout" => "", "stderr" => ""}
    passed = actual.result["state"] == "exited" and actual.ownership["logical_success"] == true and
      is_map(command) and command["exit_code"] == 0 and command["target"]["exit_code"] == 0
    result = %{schema: "snakebridge.observer.scope/1", state: if(passed, do: "exited", else: "failed"),
      executable: executable, executable_sha256: selected["sha256"], argv: args, cwd: cwd,
      command_id: outer.command_id, os_pid: if(command && command["target"], do: command["target"]["os_pid"]),
      exit_status: if(command, do: command["exit_code"]), root_exit_observed: true, output_complete: true,
      owner_down_observed: true, native_retirement_verified: true, original_deadline_ms: ending,
      input: %{"path" => path.(".input.json"), "sha256" => digest(bytes)},
      result: actual.result, ownership: actual.ownership, scope_owner: Map.delete(outer, :output), clock: clock,
      helper: %{"path" => @helper, "sha256" => helper_sha}, python_image: python_image,
      output: if(Keyword.get(opts, :separate, false), do: channels["stdout"], else: channels["stdout"] <> channels["stderr"]),
      stderr: channels["stderr"], receipt: path.(".joined.json")}
    File.write!(result.receipt, JSON.encode!(Map.drop(result, [:output, :stderr])), [:exclusive, :sync])
    result
  end

  defp complete?(result), do: result.root_exit_observed and result.output_complete and
    result.owner_down_observed and Map.get(result, :native_retirement_verified, false)

  def verify!(input_path, input_sha256, helper_pid) do
    input_bytes = bytes!(input_path, 65_536)
    true = digest(input_bytes) == input_sha256
    input = json!(input_bytes)
    exact!(input, ~w(schema executable python args cwd environment timeout_ms original_end_monotonic_ns stdout stderr receipt))
    true = input["schema"] == "snake.native-scope.command/1"
    true = is_integer(helper_pid) and helper_pid > 0
    for name <- ~w(executable python) do
      exact!(input[name], ~w(path sha256))
      true = Path.type(input[name]["path"]) == :absolute and digest?(input[name]["sha256"])
    end
    result_bytes = bytes!(input["receipt"], 262_144)
    result = json!(result_bytes)
    exact!(result, ~w(schema state failure input_sha256 owner_pid python original_timeout_ms original_end_monotonic_ns ownership stdout stderr))
    true = result["schema"] == "snake.native-scope.result/1" and result["input_sha256"] == input_sha256
    true = result["owner_pid"] == helper_pid and result["python"] == input["python"]
    true = result["original_timeout_ms"] == input["timeout_ms"] and input["timeout_ms"] in 1..1_800_000
    true = result["original_end_monotonic_ns"] == input["original_end_monotonic_ns"]
    ownership = result["ownership"]
    exact!(ownership, ~w(path sha256))
    true = ownership["path"] == input["receipt"] <> ".ownership.json"
    owned_bytes = bytes!(ownership["path"], 262_144)
    true = digest(owned_bytes) == ownership["sha256"]
    owned = json!(owned_bytes)
    tools = Map.new(~w(python executable), fn name -> {input[name]["path"], input[name]["sha256"]} end)
    images = Map.new(tools, fn {launcher, _} -> {launcher, PythonImage.capture!(launcher)} end)
    :ok = PythonOwnership.verify!(ownership["path"], helper_pid, tools, images, input["timeout_ms"], 0,
      input["original_end_monotonic_ns"])
    true = length(owned["commands"]) in 0..1
    for command <- owned["commands"] do
      true = command["ordinal"] == 0 and PythonImage.route_key!(command["executable"]) == PythonImage.route_key!(input["executable"]["path"])
      true = command["executable_sha256"] == input["executable"]["sha256"]
      true = command["argv_sha256"] == argv_sha256([input["executable"]["path"] | input["args"]])
    end
    case result["state"] do
      "exited" ->
        true = is_nil(result["failure"])
        [command] = owned["commands"]
        true = command["state"] == "exited" and command["executable_sha256"] == input["executable"]["sha256"]
        for channel <- ~w(stdout stderr) do
          pin = result[channel]
          exact!(pin, ~w(path bytes sha256))
          true = pin["path"] == input[channel]
          data = bytes!(pin["path"], 8_388_608)
          true = pin["bytes"] == byte_size(data) and pin["sha256"] == digest(data)
          true = command[channel]["retained_bytes"] == byte_size(data) and
            command[channel]["observed_bytes"] == byte_size(data) and command[channel]["sha256"] == pin["sha256"]
        end
      "failed" ->
        true = is_binary(result["failure"]) and byte_size(result["failure"]) in 1..128
        true = is_nil(result["stdout"]) and is_nil(result["stderr"]) and owned["logical_success"] == false
    end
    %{result: result, ownership: owned, receipt_sha256: digest(result_bytes), input: input}
  end

  @doc false
  def argv_sha256(argv) do
    # Match the source-owned Python json.dumps(..., separators=(",", ":"))
    # byte formula, including its default ASCII/surrogate escaping.
    argv |> JSON.encode!() |> String.to_charlist() |> Enum.map(fn
      code when code < 0x7F -> <<code>>
      code when code <= 0xFFFF -> escape(code)
      code -> [escape(0xD800 + Bitwise.bsr(code - 0x10000, 10)),
        escape(0xDC00 + Bitwise.band(code - 0x10000, 0x3FF))]
    end) |> IO.iodata_to_binary() |> digest()
  end
  defp escape(code), do: "\\u" <> (code |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(4, "0"))

  defp bytes!(path, maximum) do
    %{type: :regular, size: size} = File.lstat!(path)
    true = size in 0..maximum
    value = File.open!(path, [:read, :binary], fn io ->
      case IO.binread(io, maximum + 1) do :eof -> ""; bytes -> bytes end
    end)
    true = is_binary(value) and byte_size(value) == size
    value
  end
  defp json!(bytes) do
    {value, _, ""} = :json.decode(bytes, nil, %{null: nil, object_start: fn _ -> %{} end,
      object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
      object_finish: fn object, acc -> {object, acc} end})
    value
  end
  defp exact!(value, keys), do: true = is_map(value) and Enum.sort(Map.keys(value)) == Enum.sort(keys)
  defp digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)
  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
