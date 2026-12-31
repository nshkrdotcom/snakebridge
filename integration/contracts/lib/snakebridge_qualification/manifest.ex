defmodule SnakeBridge.Qualification.Manifest do
  @moduledoc false
  @excluded ~w(.git _build deps target .venv __pycache__ .pytest_cache .mypy_cache .ruff_cache .DS_Store)
  @max_file 67_108_864
  def hash(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  def canonical(value), do: SnakeBridge.Compiler.Identity.ordered_json(value)
  def digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)
  def id?(value), do: is_binary(value) and byte_size(value) in 1..128 and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/, value)
  def exact!(value, keys) when is_map(value) do
    true = Enum.sort(Map.keys(value)) == Enum.sort(keys)
    value
  end
  def json!(path, limit \\ 4_194_304), do: path |> bytes!(limit) |> decode!()
  def decode!(bytes) when is_binary(bytes) and byte_size(bytes) <= 4_194_304 do
    {value, _, ""} = :json.decode(bytes, nil, %{null: nil, object_start: fn _ -> %{} end,
      object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
      object_finish: fn object, acc -> {object, acc} end})
    value
  end
  def bytes!(path, limit \\ @max_file) do
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
    true = size <= limit
    File.open!(path, [:read, :binary], fn io ->
      bytes = case IO.binread(io, limit + 1) do :eof -> ""; bytes -> bytes end
      true = is_binary(bytes) and byte_size(bytes) == size
      bytes
    end)
  end
  def file_hash!(path) do
    %{type: :regular, size: size} = File.lstat!(path)
    true = size in 1..536_870_912
    File.open!(path, [:read, :binary], fn io ->
      {hash, actual} = file_hash_stream(io, :crypto.hash_init(:sha256), 0, size)
      true = actual == size
      Base.encode16(:crypto.hash_final(hash), case: :lower)
    end)
  end
  defp file_hash_stream(io, hash, count, limit) do
    case IO.binread(io, 65_536) do
      :eof -> {hash, count}
      bytes when is_binary(bytes) ->
        true = count + byte_size(bytes) <= limit
        file_hash_stream(io, :crypto.hash_update(hash, bytes), count + byte_size(bytes), limit)
    end
  end
  def commitment!(path), do: %{"path" => path, "sha256" => hash(bytes!(path))}
  def verify!(%{"path" => path, "sha256" => expected}) do
    true = digest?(expected) and hash(bytes!(path)) == expected
    :ok
  end
  def write!(path, value) do
    bytes = canonical(value)
    true = byte_size(bytes) <= 4_194_304
    File.mkdir_p!(Path.dirname(path))
    File.open!(path, [:write, :binary, :exclusive], fn io -> :ok = IO.binwrite(io, bytes); :ok = :file.sync(io) end)
    path
  end
  def tree!(root), do: inventory!(root, true)
  def complete_tree!(root), do: inventory!(root, false)
  defp inventory!(root, checkout_exclusions?) do
    root = Path.expand(root)
    {:ok, %{type: :directory}} = File.lstat(root)
    rows = walk(root, "", 0, [], checkout_exclusions?) |> Enum.sort_by(& &1["path"])
    true = length(rows) <= 100_000
    true = length(Enum.uniq_by(rows, &String.downcase(&1["path"]))) == length(rows)
    rows
  end
  defp walk(root, relative, depth, acc, checkout_exclusions?) do
    true = depth <= 64 and length(acc) <= 100_000
    directory = Path.join(root, relative)
    names = File.ls!(directory) |> Enum.sort()
    true = length(names) <= 16_384 and length(Enum.uniq_by(names, &String.downcase/1)) == length(names)
    Enum.reduce(names, acc, fn name, rows ->
      path = if relative == "", do: name, else: relative <> "/" <> name
      if checkout_exclusions? and (name in @excluded or path in ["integration/contracts/qualification/results", "integration/contracts/generated", "integration/contracts/guest/src", "examples/generated", "examples/rust/generated"]) do
        rows
      else
        case File.lstat!(Path.join(root, path)) do
          %{type: :directory} -> walk(root, path, depth + 1, rows, checkout_exclusions?)
          %{type: :regular, size: size} when size <= @max_file ->
            [%{"path" => path, "bytes" => size, "sha256" => hash(bytes!(Path.join(root, path)))} | rows]
          _ -> raise ArgumentError, "non-regular frozen source entry"
        end
      end
    end)
  end
  def verify_tree!(root, expected), do: true = tree!(root) == expected
  def verify_complete_tree!(root, expected), do: true = complete_tree!(root) == expected
  def outside!(path, roots) do
    path = Path.expand(path)
    true = Enum.all?(roots, fn root -> root = Path.expand(root); path != root and not String.starts_with?(path, root <> "/") end)
    path
  end
  def host! do
    case :os.type() do {:unix,:linux} -> "linux"; {:win32,_} -> "windows"; _ -> raise "unsupported native host" end
  end
  def target! do
    true = :erlang.system_info(:wordsize) == 8
    SnakeBridge.Qualification.NativeTarget.target!()
  end
end

defmodule SnakeBridge.Qualification.Command do
  @moduledoc false
  alias SnakeBridge.Qualification.{CommandOwner, CommandLane, Manifest}
  @root Path.expand("../../../..", __DIR__)

  # Commands keep a finite physical owner through native acquisition, output
  # EOF and actual owner DOWN. Logical expiry leaves its original charge and
  # durable acquisition intent; a later receipt cannot revise the returned fact.
  def audit_root!(directory) do
    directory = Path.expand(directory)
    excluded = Path.join(@root, "integration/contracts/qualification/results")
    unless String.starts_with?(directory, excluded <> "/"), do: Manifest.outside!(directory, [@root])
    File.mkdir_p!(directory)
    Process.put({__MODULE__, :audit_root}, directory)
    directory
  end

  def run(executable, args, directory, timeout_ms, limit \\ 4_194_304, environment \\ [], options \\ []) do
    true = timeout_ms in 1..600_000
    ending = min(System.monotonic_time(:millisecond) + timeout_ms, Keyword.get(options, :deadline, System.monotonic_time(:millisecond) + timeout_ms))
    :ok = CommandLane.ensure_admission!(ending)
    if Process.get({__MODULE__, :unresolved_machine}), do:
      raise(ArgumentError, "original machine command remains unresolved; no further tool admission")
    true = Path.type(executable) == :absolute and is_list(args) and length(args) <= 128
    true = Enum.all?(args, &(is_binary(&1) and byte_size(&1) <= 4096 and not String.contains?(&1, <<0>>)))
    true = timeout_ms in 1..600_000 and limit in 1..16_777_216
    true = is_list(environment) and length(environment) <= 32 and Enum.all?(environment, fn {key, value} ->
      is_binary(key) and is_binary(value) and byte_size(key) <= 128 and byte_size(value) <= 4096 and
        not String.contains?(key, ["=", <<0>>]) and not String.contains?(value, <<0>>)
    end)
    environment = environment |> Map.new() |> Map.put("PYTHONDONTWRITEBYTECODE", "1") |> Map.to_list()
    true = length(environment) <= 32
    if :os.type() == {:win32, :nt} and String.downcase(Path.extname(executable)) in ~w(.bat .cmd .com) do
      true = Enum.all?([executable, directory | args], fn value ->
        not String.contains?(value, ["%", "!", "&", "|", "<", ">", "^", "\"", "\r", "\n"])
      end)
    end
    audit = Process.get({__MODULE__, :audit_root}) || audit_root!(Path.join(System.tmp_dir!(),
      "snakebridge-command-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)))
    result = CommandOwner.run(executable, args, cd: directory, audit: audit,
      timeout: timeout_ms, deadline: ending, max_output: limit, env: environment,
      retirement_check: Keyword.get(options, :retirement_check, fn _ -> :ok end))
    passed = result.state == "exited" and result.exit_status == 0 and result.output_complete and
      result.root_exit_observed and result.owner_down_observed and result.native_retirement_verified
    %{status: if(passed, do: "passed", else: "failed"),
      reason: if(result.state == "exited", do: "exit", else: result.state),
      exit_code: result.exit_status, output: result.output,
      cleanup: if(result.root_exit_observed and result.owner_down_observed and result.native_retirement_verified,
        do: "root_exit_observed", else: "unresolved"),
      executable_sha256: result.executable_sha256, argv: args,
      elapsed_ms: Map.get(result, :elapsed_ms, max(System.monotonic_time(:millisecond) - result.started_ms, 0)),
      original_os_pid: result.os_pid, original_deadline_ms: result.original_deadline_ms,
      command_id: result.command_id, ownership_directory: audit,
      output_complete: result.output_complete, root_exit_observed: result.root_exit_observed,
      owner_down_observed: result.owner_down_observed}
  end

  def machine(executable, args, directory, timeout_ms, limit, environment, python) do
    true = timeout_ms in 1..600_000 and limit in 1..8_388_608
    ending = System.monotonic_time(:millisecond) + timeout_ms
    :ok = CommandLane.ensure_admission!(ending)
    if Process.get({__MODULE__, :unresolved_machine}), do:
      raise(ArgumentError, "original machine command remains unresolved; no further tool admission")
    audit = Process.get({__MODULE__, :audit_root}) || audit_root!(Path.join(System.tmp_dir!(),
      "snakebridge-machine-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)))
    helper = Path.expand("../../fixtures/foundation/capture_command.py", __DIR__)
    helper_sha = Manifest.hash(Manifest.bytes!(helper))
    id = "machine-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    path = fn suffix -> Path.join(audit, id <> suffix) end
    input = %{"schema" => "snake.packages.command/1", "executable" => executable, "args" => args,
      "cwd" => Path.expand(directory), "environment" => Map.new(environment) |> Map.put("PYTHONDONTWRITEBYTECODE", "1"),
      "timeout_ms" => timeout_ms, "limit" => limit,
      "stdout" => path.(".stdout"), "stderr" => path.(".stderr"), "receipt" => path.(".result.json")}
    input_sha = Manifest.hash(Manifest.canonical(input))
    Manifest.write!(path.(".input.json"), input)
    python_image = SnakeBridge.Observer.PythonImage.capture!(python)
    {python_program, python_environment} = SnakeBridge.Observer.PythonImage.launch!(python, python_image, [])
    Process.put({__MODULE__, :machine_child_retired}, false)
    try do
      outer = run(python_program, ["-I", "-B", helper, path.(".input.json")], directory, timeout_ms, 65_536, python_environment,
        deadline: ending, retirement_check: fn owner ->
          _ = SnakeBridge.Observer.PythonImage.verify!(python, python_image)
          child = Manifest.json!(path.(".result.json"))
          Manifest.exact!(child, ~w(acquisition_intent attempt channels descendant_cessation elapsed_ms executable_sha256 exit failure input_sha256 original_timeout_ms os_pid output_complete owner_pid root_exit_observed schema state))
          true = child["schema"] == "snake.packages.command-result/1"
          true = child["input_sha256"] == input_sha and Manifest.hash(Manifest.bytes!(path.(".input.json"))) == input_sha
          true = child["owner_pid"] == owner.os_pid and child["root_exit_observed"] == true and child["output_complete"] == true
          true = is_integer(child["exit"]) and is_integer(child["os_pid"]) and child["os_pid"] > 0
          true = child["acquisition_intent"] == path.(".result.json.acquisition-intent.json")
          true = child["original_timeout_ms"] == timeout_ms and helper_sha == Manifest.hash(Manifest.bytes!(helper))
          true = child["executable_sha256"] == Manifest.file_hash!(executable)
          intent = Manifest.json!(child["acquisition_intent"])
          Manifest.exact!(intent, ~w(schema phase attempt owner_pid input_sha256 executable_sha256 child_pid original_end_monotonic_ms original_timeout_ms physical_completion descendant_cessation))
          true = intent["schema"] == "snake.packages.command-acquisition/1" and intent["phase"] == "intent"
          true = intent["attempt"] == child["attempt"] and intent["owner_pid"] == owner.os_pid
          true = intent["input_sha256"] == child["input_sha256"] and intent["executable_sha256"] == child["executable_sha256"]
          true = intent["original_timeout_ms"] == timeout_ms and is_integer(intent["original_end_monotonic_ms"])
          true = is_nil(intent["child_pid"]) and intent["physical_completion"] == "unresolved" and intent["descendant_cessation"] == "not_inferred"
          validate_machine_channels!(child, path, limit)
          :ok
        end)
      true = outer.status == "passed" and outer.output_complete and outer.owner_down_observed
      child = Manifest.json!(path.(".result.json"))
      true = child["schema"] == "snake.packages.command-result/1"
      true = child["input_sha256"] == input_sha and Manifest.hash(Manifest.bytes!(path.(".input.json"))) == input_sha
      true = helper_sha == Manifest.hash(Manifest.bytes!(helper))
      if child["root_exit_observed"] == true and child["output_complete"] == true and is_integer(child["exit"]),
        do: Process.put({__MODULE__, :machine_child_retired}, true)
      true = child["state"] == "exited" and child["exit"] == 0 and child["root_exit_observed"] == true and child["output_complete"] == true
      channels = Map.new(~w(stdout stderr), fn name ->
        bytes = Manifest.bytes!(path.("." <> name), limit)
        pin = child["channels"][name]
        true = pin["path"] == path.("." <> name) and pin["bytes"] == byte_size(bytes) and pin["sha256"] == Manifest.hash(bytes)
        {name, bytes}
      end)
      record = %{"helper_sha256" => helper_sha, "helper_python_image" => python_image,
        "helper_command" => Map.delete(outer, :output),
        "child" => child, "input" => Manifest.commitment!(path.(".input.json"))}
      Manifest.write!(path.(".joined.json"), record)
      %{status: "passed", reason: "exit", exit_code: 0, cleanup: "root_exit_observed",
        output: channels["stdout"], stderr: channels["stderr"], original_os_pid: child["os_pid"],
        executable_sha256: child["executable_sha256"], argv: args, elapsed_ms: outer.elapsed_ms,
        command_id: id, original_deadline_ms: outer.original_deadline_ms, ownership_directory: audit,
        output_complete: true, root_exit_observed: true, owner_down_observed: true,
        machine_receipt: Manifest.commitment!(path.(".joined.json"))}
    catch
      kind, reason ->
        # An exited Python helper cannot retire a still-acquiring/running Cargo
        # child. Missing original child evidence keeps this admission charged.
        unless Process.get({__MODULE__, :machine_child_retired}), do:
          Process.put({__MODULE__, :unresolved_machine}, %{id: id, input: path.(".input.json")})
        :erlang.raise(kind, reason, __STACKTRACE__)
    after
      Process.delete({__MODULE__, :machine_child_retired})
    end
  end
  defp validate_machine_channels!(child, path, limit) do
    true = is_binary(child["attempt"]) and Regex.match?(~r/\A[0-9a-f]{32}\z/, child["attempt"])
    true = child["state"] in ~w(exited deadline output_limit cancelled io_or_process_error executable_changed)
    true = child["descendant_cessation"] == "not_inferred"
    true = is_integer(child["elapsed_ms"]) and child["elapsed_ms"] >= 0
    if child["state"] == "exited" do
      true = is_nil(child["failure"]) and Enum.sort(Map.keys(child["channels"])) == ~w(stderr stdout)
      for name <- ~w(stdout stderr) do
        pin = child["channels"][name]
        true = Enum.sort(Map.keys(pin)) == ~w(bytes path sha256)
        bytes = Manifest.bytes!(path.("." <> name), limit)
        true = pin["path"] == path.("." <> name) and pin["bytes"] == byte_size(bytes) and pin["sha256"] == Manifest.hash(bytes)
      end
    else
      true = is_nil(child["channels"]) and is_binary(child["failure"]) and byte_size(child["failure"]) in 1..128
    end
    :ok
  end

end
