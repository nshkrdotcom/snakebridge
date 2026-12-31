defmodule SnakeBridge.Observer.Command do
  @moduledoc "Finite authoring command ownership with retained acquisition, output and retirement evidence."
  alias SnakeBridge.Observer.{CommandOwner, CommandLane}
  @maximum 8_388_608

  @doc "Set explicit author-time tool routes and the retained command directory for this caller."
  def configure!(options) do
    ensure_admission!()
    true = Keyword.keyword?(options) and Keyword.keys(options) -- ~w(audit python cargo rustc rustdoc mix elixir rust_observer observer_python observer_environment observer_environment_sha256)a == []
    for {name, path} <- options do
      if name == :observer_environment_sha256 do
        true = is_binary(path) and Regex.match?(~r/\A[0-9a-f]{64}\z/, path)
      else
        true = is_binary(path) and Path.type(path) == :absolute and byte_size(path) <= 4096
        cond do
          name == :observer_environment -> true = File.dir?(path)
          name != :audit -> true = File.regular?(path)
          true -> :ok
        end
      end
    end
    Process.put({__MODULE__, :configuration}, Map.new(options))
    Process.delete({__MODULE__, :selected_pins})
    Process.delete({__MODULE__, :python_images})
    if options[:audit], do: audit!(audit: options[:audit])
    :ok
  end

  @doc "Configure an approved actual tools receipt; reobserve every executable and the complete authoring environment."
  def configure_receipt!(path, audit) do
    %{type: :regular, size: size} = File.lstat!(path)
    true = Path.type(path) == :absolute and size in 1..67_108_864
    bytes = File.open!(path, [:read, :binary], fn io -> IO.binread(io, 67_108_865) end)
    true = is_binary(bytes) and byte_size(bytes) == size
    {record, _, ""} = :json.decode(bytes, nil, %{null: nil, object_start: fn _ -> %{} end,
      object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
      object_finish: fn object, acc -> {object, acc} end})
    true = Enum.sort(Map.keys(record)) == ~w(elixir host host_id observer_environment otp python_environment rust_observer schema state target tools)
    true = record["schema"] == "snakebridge.ffi.tools/1" and record["state"] == "executed_passed"
    true = Enum.sort(Map.keys(record["tools"])) == ~w(cargo elixir mix observer_python python rustc rustdoc)
    for {name, tool} <- record["tools"] do
      fields = if name in ~w(python observer_python), do: ~w(argv executable image observation sha256), else: ~w(argv executable observation sha256)
      true = Enum.sort(Map.keys(tool)) == fields
      true = tool["sha256"] == file_hash!(tool["executable"])
      true = tool["argv"] == ["--version"] and is_binary(tool["observation"])
      if name in ~w(python observer_python), do: SnakeBridge.Observer.PythonImage.verify!(tool["executable"], tool["image"])
    end
    observer = record["rust_observer"]
    true = observer["sha256"] == file_hash!(observer["path"])
    environment = record["observer_environment"]
    true = Enum.sort(Map.keys(environment)) == ~w(inventory root sha256)
    actual = SnakeBridge.Observer.AuthoringEnvironment.verify!(environment["root"],
      record["tools"]["observer_python"]["executable"], environment["sha256"])
    true = actual["inventory"] == environment["inventory"]
    options = for name <- ~w(python cargo rustc rustdoc mix elixir observer_python)a,
      do: {name, record["tools"][Atom.to_string(name)]["executable"]}
    :ok = configure!(options ++ [audit: Path.expand(audit), rust_observer: observer["path"],
      observer_environment: environment["root"], observer_environment_sha256: environment["sha256"]])
    pins = Map.new(record["tools"], fn {_, tool} -> {tool["executable"], tool["sha256"]} end)
      |> Map.put(observer["path"], observer["sha256"])
    images = Map.new(~w(python observer_python), fn name ->
      tool = record["tools"][name]
      {tool["executable"], tool["image"]}
    end)
    pins = Enum.reduce(images, pins, fn {_, image}, acc -> Map.put(acc, image["path"], image["sha256"]) end)
    Process.put({__MODULE__, :selected_pins}, pins)
    Process.put({__MODULE__, :python_images}, images)
    :ok
  end

  @doc "Return an explicitly configured selected tool, never resolve a compiler through PATH."
  def selected!(name) when name in [:python, :cargo, :rustc, :rustdoc, :mix, :elixir, :rust_observer, :observer_python] do
    path = Map.fetch!(configuration(), name)
    verify_selected!(path)
    path
  end

  defp verify_selected!(path, supplied \\ nil) do
    if pins = Process.get({__MODULE__, :selected_pins}) do
      expected = Map.get(pins, path) || supplied || raise(ArgumentError, "unselected additional native tool")
      true = is_binary(expected) and Regex.match?(~r/\A[0-9a-f]{64}\z/, expected)
      true = file_hash!(path) == expected
      if supplied, do: true = supplied == expected
    else
      if supplied, do: true = file_hash!(path) == supplied
    end
    :ok
  end

  @doc "Exact selected native compiler routes; no PATH or rustup fallback."
  def native_tools! do
    compilers = Map.new(~w(cargo rustc rustdoc)a, fn name ->
      path = selected!(name)
      true = Path.type(path) == :absolute
      {Atom.to_string(name), %{"path" => path, "sha256" => file_hash!(path)}}
    end)
    python = selected!(:python) |> python_image!() |> Map.take(~w(path sha256))
    scope = SnakeBridge.Observer.NativeScope.helper_source!()
    Map.merge(compilers, %{"python" => python, "native-owner" => %{"path" => scope, "sha256" => file_hash!(scope)}})
  end

  @doc "Revalidate the separately frozen authoring interpreter and complete environment."
  def observer_environment! do
    config = configuration()
    SnakeBridge.Observer.AuthoringEnvironment.verify!(Map.fetch!(config, :observer_environment),
      Map.fetch!(config, :observer_python), Map.fetch!(config, :observer_environment_sha256))
  end

  @doc false
  def receipt_path!(tag) when tag in ["native-observer", "python-observer", "authoring-environment"] do
    Path.join(audit!([]), tag <> "-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) <> ".json")
  end

  @doc false
  def directory!("signing") do
    path = Path.join(audit!([]), "signing-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower))
    File.mkdir!(path)
    path
  end

  @doc false
  def launcher(executable, args), do: executable!(executable, args)

  @doc "Run a fixed Python probe on its pinned actual native image."
  def python_probe!(executable, args, opts \\ []) do
    image = python_image!(executable)
    original = Keyword.get(opts, :retirement_check, fn _ -> :ok end)
    # A selected Windows venv redirector stays inside the original Job; only
    # the separate native scope helper is launched on the actual base image.
    capture!(executable, args, opts |> Keyword.put(:retirement_check, fn receipt ->
      _ = SnakeBridge.Observer.PythonImage.verify!(executable, image)
      original.(receipt)
    end))
  end

  @doc "Execute a Python observer and validate its original nested native scope while the outer worker is charged."
  def python_observer!(executable, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 180_000)
    ending = min(System.monotonic_time(:millisecond) + timeout,
      Keyword.get(opts, :deadline, System.monotonic_time(:millisecond) + timeout))
    true = timeout in 1..600_000
    tools = Keyword.get(opts, :native_tools, [executable])
      |> Enum.uniq() |> Map.new(&{Path.expand(&1), file_hash!(&1)})
    images = Map.new(tools, fn {launcher, _} -> {launcher, python_image!(launcher)} end)
    {program, environment} = SnakeBridge.Observer.PythonImage.launch!(executable,
      Map.fetch!(images, Path.expand(executable)), Keyword.get(opts, :env, []))
    minimum = Keyword.get(opts, :minimum_commands, 1)
    true = minimum in 0..1
    receipt = receipt_path!("python-observer")
    audit = audit!(opts)
    {native_end, _clock} = SnakeBridge.Observer.NativeScope.clock!(Map.fetch!(images, Path.expand(executable)),
      Path.expand(Keyword.get(opts, :cd, File.cwd!())), audit, timeout, ending)
    original_capture!(program, args ++ ["--owner-receipt", receipt, "--timeout-ms", Integer.to_string(timeout),
      "--original-end-ns", Integer.to_string(native_end)],
      opts |> Keyword.delete(:native_tools) |> Keyword.delete(:minimum_commands)
      |> Keyword.put(:env, environment)
      |> Keyword.put(:timeout, timeout) |> Keyword.put(:deadline, ending)
      |> Keyword.put(:retirement_check, fn original ->
        SnakeBridge.Observer.PythonOwnership.verify!(receipt, original.os_pid, tools, images, timeout, minimum, native_end)
      end))
  end

  @doc "Capture a bounded native command tree, including descendants which close all inherited output."
  def capture!(executable, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 180_000)
    ending = min(System.monotonic_time(:millisecond) + timeout,
      Keyword.get(opts, :deadline, System.monotonic_time(:millisecond) + timeout))
    ensure_admission!(ending)
    selected = selected_route!(executable)
    selected_sha = file_hash!(selected)
    {program, launched} = executable!(executable, args, Keyword.get(opts, :expected_sha256))
    python = Keyword.get(opts, :python) || configuration()[:python] ||
      raise(ArgumentError, "explicit selected Python3.13 is required for the original native command scope")
    verify_selected!(python)
    python_image = python_image!(python)
    original = Keyword.get(opts, :retirement_check)
    result = SnakeBridge.Observer.NativeScope.run(program, launched,
      python: python, python_image: python_image, cd: Path.expand(Keyword.get(opts, :cd, File.cwd!())), audit: audit!(opts),
      timeout: timeout, deadline: ending, max_output: Keyword.get(opts, :max_output, 16_777_216),
      separate: Keyword.get(opts, :separate, false), env: environment(opts),
      retirement_check: fn native ->
        true = file_hash!(selected) == selected_sha
        if original, do: true = original.(native) == :ok
        :ok
      end)
    unless result.state == "exited" and result.exit_status == 0 and
        result.root_exit_observed and result.output_complete and result.owner_down_observed and result.native_retirement_verified,
      do: raise(ArgumentError, "authoring native command failed; retain #{result.receipt}")
    result
  end

  @doc "Capture independent finite stdout/stderr from the same original native command tree."
  def machine!(executable, args, opts \\ []) do
    check = Keyword.get(opts, :retirement_check)
    opts = opts |> Keyword.put_new(:timeout, 600_000) |> Keyword.put_new(:max_output, @maximum)
      |> Keyword.put(:separate, true)
    opts = if check, do: Keyword.put(opts, :retirement_check, fn original ->
      check.(%{"os_pid" => original.os_pid, "original_scope" => original.original_scope})
    end), else: opts
    capture!(executable, args, opts)
  end

  defp original_capture!(executable, args, opts) do
    timeout = Keyword.get(opts, :timeout, 180_000)
    ending = min(System.monotonic_time(:millisecond) + timeout, Keyword.get(opts, :deadline, System.monotonic_time(:millisecond) + timeout))
    ensure_admission!(ending)
    {executable, args} = executable!(executable, args, Keyword.get(opts, :expected_sha256))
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

  defp python_image!(launcher) do
    case Process.get({__MODULE__, :python_images}) do
      nil -> SnakeBridge.Observer.PythonImage.capture!(launcher)
      selected -> SnakeBridge.Observer.PythonImage.verify!(launcher, Map.fetch!(selected, launcher))
    end
  end

  defp ensure_admission!(ending \\ System.monotonic_time(:millisecond) + 1000) do
    :ok = CommandLane.ensure_admission!(ending)
    if Process.get({__MODULE__, :unresolved}) or Process.get({CommandOwner, :unresolved}),
      do: raise(ArgumentError, "original authoring tool remains unresolved; no new command admitted")
  end

  defp executable!(tool, args, supplied \\ nil) do
    path = selected_route!(tool)
    verify_selected!(path, supplied)
    unless is_list(args) and length(args) <= 128 and Enum.all?(args,
      &(is_binary(&1) and byte_size(&1) <= 8192 and not String.contains?(&1, <<0>>))),
      do: raise(ArgumentError, "invalid finite authoring arguments")
    script_launcher!(path, args)
  end

  defp selected_route!(tool) do
    tool = case tool do
      "cargo" -> configuration()[:cargo] || tool
      "rustc" -> configuration()[:rustc] || tool
      "rustdoc" -> configuration()[:rustdoc] || tool
      "mix" -> configuration()[:mix] || tool
      "elixir" -> configuration()[:elixir] || tool
      _ -> tool
    end
    path = System.find_executable(tool) || raise(ArgumentError, "missing authoring tool #{tool}")
    Path.expand(path)
  end

  defp script_launcher!(path, args) do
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
      if(routes[:rustc], do: [{"RUSTC", routes[:rustc]}], else: []) ++
      if(routes[:rustdoc], do: [{"RUSTDOC", routes[:rustdoc]}], else: [])
    expected = Map.new(defaults)
    overrides = Keyword.get(opts, :env, [])
    true = is_list(overrides) and length(overrides) == length(Enum.uniq_by(overrides, fn {key, _} -> String.upcase(key) end))
    for {key, value} <- overrides, String.upcase(key) in ~w(CARGO RUSTC RUSTDOC RUSTUP_AUTO_INSTALL) do
      true = Map.fetch!(expected, String.upcase(key)) == value
    end
    Map.merge(expected, Map.new(overrides)) |> Map.to_list()
  end

  defp file_hash!(path) do
    %{type: :regular, size: size} = File.lstat!(path)
    true = size in 1..536_870_912
    File.open!(path, [:read, :binary], fn io ->
      {hash, actual} = hash_stream(io, :crypto.hash_init(:sha256), 0, size)
      true = actual == size
      Base.encode16(:crypto.hash_final(hash), case: :lower)
    end)
  end
  defp hash_stream(io, hash, count, limit) do
    case IO.binread(io, 65_536) do
      :eof -> {hash, count}
      bytes when is_binary(bytes) ->
        true = count + byte_size(bytes) <= limit
        hash_stream(io, :crypto.hash_update(hash, bytes), count + byte_size(bytes), limit)
    end
  end

end
