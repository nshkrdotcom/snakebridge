defmodule SnakeBridge.Observer.Linked do
  @moduledoc "Acquire module inventories and selected source evidence with the prepared observer."
  alias SnakeBridge.Compiler.LinkedFrontend

  defmodule ObservationError do
    defexception [:stage, :module, :interpreter, :reason]
    @impl true
    def message(error), do: "Python observation failed " <> inspect(Map.from_struct(error))
  end

  @doc "Build the linked Surface input from a trusted library manifest and a prepared tool."
  def library(entry, root) do
    exe = executable(entry, root)
    spec = acquire(entry, exe, root)

    Enum.reduce([:preferred, :exclude, :public_api], spec, fn key, acc ->
      field = Atom.to_string(key)
      if Map.has_key?(entry, field), do: Map.put(acc, key, entry[field]), else: acc
    end)
  end

  @doc "Resolve a single manifest selector for planning and local preparation."
  def executable(%{"language" => language} = entry, root) do
    case {language, Map.to_list(Map.take(entry, ~w(executable environment cargo_target)))} do
      {_, [{"executable", path}]} when is_binary(path) and path != "" ->
        Path.expand(path, root)

      {"python", [{"environment", dir}]} when is_binary(dir) and dir != "" ->
        SnakeBridge.Env.Providers.Venv.executable(Path.expand(dir, root))

      {"rust", [{"cargo_target", dir}]} when is_binary(dir) and dir != "" ->
        suffix = if match?({:win32, _}, :os.type()), do: ".exe", else: ""
        target = System.get_env("CARGO_TARGET_DIR") || Path.expand(dir, root)
        Path.expand("debug/snakebridge-rust-observer" <> suffix, target)

      {_, []} ->
        tool =
          case language do
            "python" -> if match?({:win32, _}, :os.type()), do: "python.exe", else: "python3"
            "rust" -> "snakebridge-rust-observer"
          end

        System.find_executable(tool) || raise ArgumentError, "missing observer tool #{tool}"

      _ ->
        raise ArgumentError, "expected one compatible tool selector for #{language}"
    end
  end

  defp acquire(
         %{
           "language" => "python",
           "runtime_observation" => true,
           "module" => module,
           "modules" => modules
         } = entry,
         exe,
         _root
       )
       when is_list(modules) and length(modules) in 1..128 do
    route = fn name ->
      [leaf | parts] = name |> String.split(".") |> Enum.reverse()
      [Enum.reverse(parts) |> Enum.join("."), leaf]
    end

    policy = %{
      keywords: Map.new(entry["keywords"] || %{}, fn {k, rules} -> {route.(k), rules} end),
      conversions: Map.get(entry, "conversions", %{}),
      rename: Map.new(entry["rename"] || %{}, fn {k, v} -> {route.(k), v} end),
      types:
        Map.new(entry["types"] || %{}, fn {k, types}
                                          when is_list(types) and length(types) in 1..65 ->
          {out, inputs} = List.pop_at(types, -1)

          unless Enum.all?(types, &(&1 in ~w(string bytes boolean float i64 json))),
            do: raise(ArgumentError, "invalid type domain")

          {route.(k), {inputs, out}}
        end),
      alternatives:
        Map.new(entry["alternatives"] || %{}, fn {lib, pairs} ->
          {lib, Enum.map(pairs, fn [key, val] -> {key, val} end)}
        end)
    }

    unless Enum.all?(policy.conversions, fn {_, v} ->
             v in ["compression", "image", "deserialize_json"]
           end),
           do: raise(ArgumentError, "unsupported Python conversion")

    receivers = Map.get(entry, "receivers", %{})

    unless Map.keys(receivers) -- modules == [],
      do: raise(ArgumentError, "unknown receiver module")

    inventory = python_inventory(exe, modules, receivers)

    for observed <- inventory,
        expected = entry["python_version"],
        expected != observed["environment"]["python"]["version"] do
      observation_error(
        :version,
        observed["root"],
        exe,
        {expected, observed["environment"]["python"]["version"]}
      )
    end

    LinkedFrontend.library(:python, module, inventory, policy)
  end

  defp acquire(
         %{"language" => "rust", "module" => module, "modules" => modules, "manifest" => manifest} =
           entry,
         exe,
         root
       )
       when is_list(modules) and length(modules) in 1..128 do
    if Map.has_key?(entry, "rename"), do: raise(ArgumentError, "use public_api for Rust names")

    adapters = %{
      "json" => :json,
      "reader" => :reader,
      "image" => :image
    }

    policy =
      Map.new(entry["conversions"] || %{}, fn {ns, name} -> {ns, Map.fetch!(adapters, name)} end)

    LinkedFrontend.library(
      :rust,
      module,
      rust_inventory(exe, Path.expand(manifest, root), modules),
      policy
    )
  end

  defp acquire(_, _, _),
    do: raise(ArgumentError, "invalid linked library or missing runtime observation approval")

  defp python_inventory(exe, modules, receivers) do
    {:ok, root} = SnakeBridge.Observer.python_path()

    for module <- Enum.sort(modules) do
      args =
        SnakeBridge.Env.bundled_args(
          [{root, "snakebridge_observe"}],
          [],
          "snakebridge_observe",
          [
            "--module",
            module,
            "--surface",
            "linked"
          ] ++ Enum.flat_map(receivers[module] || [], &["--receiver", &1])
        )

      case command(exe, args, module) do
        {data, 0} when byte_size(data) <= 16_777_216 ->
          case JSON.decode(data) do
            {:ok, %{"root" => ^module, "failures" => []} = inventory} -> inventory
            {:ok, %{"failures" => errors}} -> observation_error(:inspect, module, exe, errors)
            _ -> observation_error(:decode, module, exe, :invalid_inventory)
          end

        {_, status} ->
          observation_error(:observe, module, exe, {:exit_or_limit, status})
      end
    end
  end

  defp command(exe, args, module) do
    System.cmd(exe, args)
  rescue
    error in ErlangError -> observation_error(:start, module, exe, error.original)
  end

  defp observation_error(stage, module, exe, reason) do
    raise ObservationError, stage: stage, module: module, interpreter: exe, reason: reason
  end

  @doc "Resolve public namespaces and their crate-local re-exports from locked Cargo library targets."
  def rust_inventory(observer, manifest, modules) do
    {rustc, host, metadata} = cargo_project(manifest)
    lock = Path.join(metadata["workspace_root"], "Cargo.lock")
    {cargo, 0} = System.cmd("cargo", ["--version"])
    manifest_id = digest(bounded!(manifest))

    for namespace <- Enum.sort(modules) do
      [crate | scope] = String.split(namespace, "::")

      id = package_id!(metadata, crate)

      {:ok, _, path, resolution} =
        SnakeBridge.Observer.Cargo.resolve(
          metadata,
          %{
            "package_id" => id,
            "target" => host,
            "toolchain" => String.trim(rustc),
            "lockfile" => lock
          },
          Path.dirname(manifest)
        )

      {json, 0} =
        System.cmd(observer, ["--namespace", path, JSON.encode!(resolution["features"]) | scope])

      %{"sources" => sources} = inventory = JSON.decode!(json)
      true = sources[Path.basename(path)] == resolution["module_sha256"]

      Map.merge(inventory, %{
        "namespace" => namespace,
        "resolution" =>
          Map.merge(resolution, %{
            "cargo" => String.trim(cargo),
            "profile" => "release",
            "manifest_sha256" => manifest_id
          }),
        "source_sha256" => digest(SnakeBridge.Compiler.Identity.ordered_json(sources))
      })
    end
  end

  defp package_id!(metadata, crate) do
    %{"packages" => packages, "resolve" => %{"root" => root, "nodes" => nodes}} = metadata
    project = Enum.find(packages, &(&1["id"] == root))
    node = Enum.find(nodes, &(&1["id"] == root))
    own = for t <- project["targets"], t["name"] == crate and "lib" in t["kind"], do: root

    deps =
      for dep <- node["deps"],
          dep["name"] == crate,
          Enum.any?(dep["dep_kinds"], &is_nil(&1["kind"])),
          do: dep["pkg"]

    case own ++ deps do
      [id] -> id
      _ -> raise ArgumentError, "missing or ambiguous normal dependency #{crate}"
    end
  end

  defp cargo_project(manifest) do
    {rustc, 0} = System.cmd("rustc", ["-vV"])
    [_, host] = Regex.run(~r/^host: (\S+)/m, rustc)

    if System.get_env("CARGO_BUILD_TARGET") not in [nil, host],
      do: raise(ArgumentError, "only host Cargo target #{host} is supported")

    args = [
      "metadata",
      "--filter-platform",
      host,
      "--format-version",
      "1",
      "--locked",
      "--manifest-path",
      manifest
    ]

    case System.cmd("cargo", args) do
      {data, 0} -> {rustc, host, JSON.decode!(data)}
      _ -> raise ArgumentError, "cannot resolve locked Cargo project #{manifest}"
    end
  end

  def build_guest(%{"language" => "python"} = entry, root, [], report) do
    case Enum.uniq(Enum.map(report.resolution, & &1["interpreter_sha256"])) do
      [hash] when is_binary(hash) and byte_size(hash) == 64 -> {executable(entry, root), hash}
      _ -> raise ArgumentError, "Python observations must agree on a known interpreter digest"
    end
  end

  def build_guest(%{"language" => "rust", "manifest" => file} = entry, root, [main], report) do
    manifest = Path.expand(file, root)
    {_, host, meta} = cargo_project(manifest)
    id = meta["resolve"]["root"]

    targets =
      for %{"id" => ^id, "targets" => ts} <- meta["packages"],
          t <- ts,
          t["kind"] == ["bin"],
          Path.expand(t["src_path"]) == main,
          do: t["name"]

    name =
      case targets do
        [bin] -> bin
        _ -> raise ArgumentError, "declare one [[bin]] target in #{manifest} with path #{main}"
      end

    args = [
      "build",
      "--locked",
      "--release",
      "--manifest-path",
      manifest,
      "--target",
      host,
      "--bin",
      name,
      "--message-format=json-render-diagnostics"
    ]

    case System.cmd("cargo", args) do
      {messages, 0} ->
        artifacts =
          for line <- String.split(messages, "\n", trim: true),
              %{"reason" => "compiler-artifact"} = artifact <- [JSON.decode!(line)],
              do: artifact

        dir = Path.expand(Path.join([meta["target_directory"], host, "release"]))
        exe = SnakeBridge.Observer.Cargo.executable!(artifacts, id, name, main, dir)

        for unit <- report.resolution do
          [crate | _] = String.split(unit["namespace"], "::")

          SnakeBridge.Observer.Cargo.verify_library!(
            artifacts,
            package_id!(meta, crate),
            unit,
            dir
          )
        end

        if library(entry, root).observation["resolution"] != report.resolution,
          do: raise(ArgumentError, "Rust sources or resolution changed during build")

        {exe, fingerprint(exe)}

      _ ->
        raise ArgumentError, "Cargo could not build #{name} for #{host}"
    end
  end

  def rust(observer, path, library, symbols) do
    {data, 0} = System.cmd(observer, ["--source", path, library | symbols])
    %{"functions" => functions, "failures" => failures} = JSON.decode!(data)

    unless failures == %{} and
             Enum.sort(Map.keys(functions)) ==
               Enum.sort(Enum.map(symbols, &(library <> "::" <> &1))),
           do: raise(ArgumentError, "Rust observation does not match selected symbols")

    {:ok, source} = SnakeBridge.Build.bounded_read(path, 4_194_304)
    digest = Base.encode16(:crypto.hash(:sha256, source), case: :lower)
    Map.new(functions, fn {k, v} -> {k, Map.put(v, "source_sha256", digest)} end)
  end

  def python(exe, rows, opts \\ []) do
    accepted =
      if Keyword.keyword?(opts), do: Keyword.get(opts, :accept_unavailable, []), else: nil

    unless Keyword.keyword?(opts) and Keyword.keys(opts) in [[], [:accept_unavailable]] and
             is_list(accepted) and Enum.all?(accepted, &is_binary/1) and
             Enum.uniq(accepted) == accepted,
           do: raise(ArgumentError, "invalid explicit signature review")

    {:ok, root} = SnakeBridge.Observer.python_path()

    controls =
      ["--linked-selection", JSON.encode!(rows)] ++
        Enum.flat_map(accepted, &["--accept-unavailable", &1])

    args =
      SnakeBridge.Env.bundled_args(
        [{root, "snakebridge_observe"}],
        [],
        "snakebridge_observe",
        controls
      )

    {data, 0} = System.cmd(exe, args)
    JSON.decode!(data)
  end

  @doc "Seal portable reviewed evidence, bind the prepared installation, then publish its pin."
  def seal(language, launcher, executable_sha, wrapper, exports, root \\ nil)
      when language in ["python", "rust"] do
    unless Path.type(launcher) == :absolute and
             (is_binary(executable_sha) and Regex.match?(~r/\A[0-9a-f]{64}\z/, executable_sha)),
           do: raise(ArgumentError, "invalid prepared executable")

    files = %{"wrapper.ex" => bounded!(wrapper), "exports.json" => bounded!(exports)}

    unless byte_size(files["exports.json"]) in 1..1_048_576,
      do: raise(ArgumentError, "export table limit")

    {binding, program} = installation(language, launcher)

    actual = fingerprint(program)

    unless executable_sha == actual,
      do: raise(ArgumentError, "prepared executable changed")

    environment = inventory(binding["environment_roots"])

    manifest =
      SnakeBridge.Compiler.Identity.ordered_json(%{
        "schema" => 1,
        "language" => language,
        "target" => to_string(:erlang.system_info(:system_architecture)),
        "files" => Map.new(files, fn {name, bytes} -> {name, digest(bytes)} end),
        "executable_sha256" => actual,
        "environment" => environment
      })

    if byte_size(manifest) > 1_048_576,
      do: raise(ArgumentError, "release manifest limit")

    pin = digest(manifest)
    root = root || Path.expand("releases", Path.dirname(exports))
    destination = Path.join(root, pin)
    artifacts = Map.put(files, "manifest.json", manifest)

    publish_release(destination, artifacts, pin)

    # Installation paths are trusted local inputs, deliberately outside identity.
    binding = Map.put(binding, "manifest_sha256", pin)

    publish(
      Path.join([root, "bindings", pin <> ".json"]),
      SnakeBridge.Compiler.Identity.ordered_json(binding)
    )

    publish(Path.join(root, language <> ".pin"), pin)
  end

  defp publish_release(destination, artifacts, pin) do
    write = fn stage ->
      for {name, bytes} <- artifacts,
          do: File.write!(Path.join(stage, name), bytes, [:exclusive])

      {:ok, pin}
    end

    case SnakeBridge.Build.publish(destination, write) do
      {:ok, ^pin} ->
        :ok

      {:error, :destination_exists} ->
        {:ok, %{type: :directory}} = File.lstat(destination)
        true = Enum.sort(File.ls!(destination)) == Enum.sort(Map.keys(artifacts))
        for {name, bytes} <- artifacts, do: ^bytes = bounded!(Path.join(destination, name))

      {:error, reason} ->
        raise ArgumentError, "release publication failed: #{inspect(reason)}"
    end
  end

  defp installation("rust", launcher),
    do: {%{"launcher" => launcher, "environment_roots" => %{}, "pyvenv_cfg" => nil}, launcher}

  defp installation("python", launcher) do
    {:ok, root} = SnakeBridge.Observer.python_path()
    source = File.read!(Path.join(root, "installation.py"))
    {data, 0} = System.cmd(launcher, ["-I", "-c", source, launcher])
    %{"program" => program} = binding = JSON.decode!(data)
    {Map.delete(binding, "program"), program}
  end

  defp inventory(roots) do
    {files, _count} =
      Enum.reduce(roots, {%{}, 0}, fn {package, root}, state ->
        walk_inventory(root, package, state, 0)
      end)

    files
  end

  defp walk_inventory(path, logical, {files, count}, depth) when depth <= 32 and count < 16_384 do
    state = {files, count + 1}

    case File.lstat!(path) do
      %{type: :directory} ->
        names = File.ls!(path) |> Enum.sort()
        if length(names) > 4096, do: raise(ArgumentError, "SDK inventory limit")

        Enum.reduce(names, state, fn name, acc ->
          walk_inventory(Path.join(path, name), logical <> "/" <> name, acc, depth + 1)
        end)

      %{type: :regular} ->
        if String.ends_with?(logical, ".py") do
          inventory_file(path, logical, files, count)
        else
          state
        end

      _ ->
        raise ArgumentError, "SDK inventory contains unsupported entry"
    end
  end

  defp walk_inventory(_, _, _, _), do: raise(ArgumentError, "SDK inventory limit")

  defp inventory_file(path, logical, files, count) do
    if map_size(files) >= 4096 or byte_size(logical) > 512 or
         String.contains?(logical, "\\"),
       do: raise(ArgumentError, "SDK inventory limit")

    {Map.put(files, logical, digest(bounded!(path))), count + 1}
  end

  defp bounded!(path) do
    {:ok, %{type: :regular, size: size}} = File.stat(path)
    if size > 16_777_216, do: raise(ArgumentError, "artifact limit")

    File.open!(path, [:read, :binary], fn file ->
      bytes = IO.binread(file, 16_777_217)
      bytes = if bytes == :eof, do: "", else: bytes

      unless is_binary(bytes) and byte_size(bytes) == size,
        do: raise(ArgumentError, "artifact changed during preparation")

      bytes
    end)
  end

  defp fingerprint(path) do
    File.open!(path, [:read, :binary], fn file ->
      fingerprint_stream(file, :crypto.hash_init(:sha256))
    end)
  end

  defp fingerprint_stream(file, hash) do
    case IO.binread(file, 65_536) do
      :eof -> Base.encode16(:crypto.hash_final(hash), case: :lower)
      bytes when is_binary(bytes) -> fingerprint_stream(file, :crypto.hash_update(hash, bytes))
      _ -> raise ArgumentError, "cannot read prepared executable"
    end
  end

  defp digest(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  def publish(path, bytes) do
    case File.read(path) do
      {:ok, ^bytes} -> :ok
      _ -> replace(path, bytes)
    end
  end

  defp replace(path, bytes) do
    File.mkdir_p!(Path.dirname(path))
    stage = path <> ".tmp-" <> Base.encode16(:crypto.strong_rand_bytes(12))

    try do
      File.write!(stage, bytes, [:exclusive])
      File.rename!(stage, path)
    after
      File.rm(stage)
    end
  end
end
