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

    spec =
      if entry["handler"],
        do:
          Map.put(spec, :deployment_policy, %{
            "handler" => entry["handler"],
            "binding_abi" => "snakebridge.owned/3"
          }),
        else: spec

    Enum.reduce([:preferred, :exclude, :public_api], spec, fn key, acc ->
      field = Atom.to_string(key)

      if Map.has_key?(entry, field) and not Map.has_key?(acc, key),
        do: Map.put(acc, key, entry[field]),
        else: acc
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
      case Enum.find(Enum.sort_by(modules, &(-byte_size(&1))), fn m ->
             String.starts_with?(name, m <> ".")
           end) do
        nil ->
          [leaf | parts] = name |> String.split(".") |> Enum.reverse()
          [Enum.reverse(parts) |> Enum.join("."), leaf]

        mod ->
          rest = String.trim_leading(name, mod <> ".") |> String.split(".")
          [mod | rest]
      end
    end

    policy = %{
      readers: Map.new(entry["bounded_read"] || %{}, fn {k, v} -> {route.(k), v} end),
      documents: Enum.map(entry["json_documents"] || [], route),
      keywords: Map.new(entry["keywords"] || %{}, fn {k, rules} -> {route.(k), rules} end),
      conversions: Map.new(entry["conversions"] || %{}, fn {k, v} -> {route.(k), v} end),
      rename: Map.new(entry["rename"] || %{}, fn {k, v} -> {route.(k), v} end),
      resources: entry["resources"] || %{},
      consume: Enum.map(entry["consume"] || [], route),
      ignore_variadic: Enum.map(entry["ignore_variadic"] || [], route),
      types:
        Map.new(entry["types"] || %{}, fn {k, types}
                                          when is_list(types) and length(types) in 1..65 ->
          {out, inputs} = List.pop_at(types, -1)
          {route.(k), {inputs, out}}
        end),
      alternatives:
        Map.new(entry["alternatives"] || %{}, fn {lib, pairs} ->
          {lib, Enum.map(pairs, fn [key, val] -> {key, val} end)}
        end)
    }

    receivers = Map.get(entry, "receivers", %{})

    unless Map.keys(receivers) -- modules == [],
      do: raise(ArgumentError, "unknown receiver module")

    extra_symbols =
      (entry["preferred"] || [])
      |> Enum.map(route)
      |> Enum.reduce(%{}, fn
        [mod | path], acc when path != [] ->
          # Preserve the selected public route. Reducing codes.is_client_error
          # to codes observes an Enum constructor and silently loses the
          # actual class/static method requested by an ordinary library.
          symbol = Enum.join(path, ".")

          if mod in modules and
               Enum.all?(path, &(is_binary(&1) and not String.starts_with?(&1, "_"))),
             do: Map.update(acc, mod, [symbol], &[symbol | &1]),
             else: acc

        _, acc ->
          acc
      end)
      |> Map.new(fn {mod, syms} -> {mod, syms |> Enum.uniq() |> Enum.sort()} end)

    inventory = python_inventory(exe, modules, receivers, %{}, policy, extra_symbols)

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

    spec = LinkedFrontend.library(:python, module, inventory, policy)

    case entry["preferred"] do
      list when is_list(list) -> Map.put(spec, :preferred, Enum.map(list, route))
      _ -> spec
    end
  end

  defp acquire(
         %{"language" => "rust", "module" => module, "modules" => modules, "manifest" => manifest} =
           entry,
         exe,
         root
       )
       when is_list(modules) and length(modules) in 1..128 do
    policy =
      Map.new(entry["conversions"] || %{}, fn
        {route, "owned"} -> {route, :owned}
        {route, "retain"} -> {route, :retain}
        {route, "borrow"} -> {route, :borrow}
        {route, spec} when is_map(spec) -> {route, spec}
        {route, _} -> raise ArgumentError, "unsupported Rust conversion for #{route}"
      end)
      |> Map.put(:documents, entry["json_documents"] || [])
      |> Map.put(:resources, entry["resources"] || %{})
      |> Map.put(:monomorphize, entry["monomorphize"] || %{})
      |> Map.put(:rename, entry["rename"] || %{})
      |> Map.put(:allow_deprecated, entry["allow_deprecated"] || false)

    LinkedFrontend.library(
      :rust,
      module,
      rust_inventory(exe, Path.expand(manifest, root), modules),
      policy
    )
  end

  defp acquire(_, _, _),
    do: raise(ArgumentError, "invalid linked library or missing runtime observation approval")

  @observer_root Path.expand("..", __DIR__)

  @doc "Locate the author-time Python observer venv (griffe + mypy), isolated from target runtime venvs."
  def observer_python do
    case System.get_env("SNAKEBRIDGE_OBSERVER_PYTHON") do
      path when is_binary(path) and path != "" ->
        Path.expand(path)

      _ ->
        cand = SnakeBridge.Env.Providers.Venv.executable(Path.join(@observer_root, ".venv"))
        if File.regular?(cand), do: cand, else: nil
    end
  end

  def python_inventory(
        exe,
        modules,
        receivers,
        symbols \\ %{},
        policy \\ %{},
        extra_symbols \\ %{}
      ) do
    {:ok, root} = SnakeBridge.Observer.python_path()
    obs_py = observer_python()

    unless obs_py && File.regular?(obs_py),
      do: observation_error(:static_analysis, hd(modules), exe, :missing_observer_environment)

    {paths, 0} =
      command(exe, ["-I", "-B", "-c", "import json,sys;print(json.dumps(sys.path))"], hd(modules))

    paths = JSON.decode!(paths)

    for module <- Enum.sort(modules) do
      static =
        run_static_analysis(obs_py, root, exe, module, paths, receivers[module] || [], policy)

      if static["mypy_oracle"]["ok"] != true or
           (static["griffe"]["stub_sha256"] != nil and static["stubtest"]["checked"] != true),
         do:
           observation_error(
             :static_analysis,
             module,
             obs_py,
             static["mypy_oracle"]["error"] || static["stubtest"]["error"]
           )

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
          ] ++
            Enum.flat_map(symbols[module] || [], &["--symbol", &1]) ++
            Enum.flat_map(extra_symbols[module] || [], &["--extra-symbol", &1]) ++
            Enum.flat_map(receivers[module] || [], &["--receiver", &1])
        )

      observed =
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

      observed = Map.put(observed, "static_analysis", static)

      if static["griffe"]["stub_sha256"],
        do: put_in(observed, ["environment", "stubs"], "observed"),
        else: observed
    end
  end

  defp run_static_analysis(obs_py, py_root, target_exe, module, search_paths, receivers, policy) do
    projections = build_mypy_projections(module, policy)

    args =
      [
        "-m",
        "snakebridge_observe.static_analysis",
        "--check-stubtest",
        "--module",
        module,
        "--target-python",
        target_exe
      ] ++
        Enum.flat_map(search_paths, &["--search-path", &1]) ++
        Enum.flat_map(receivers, &["--receiver", &1]) ++
        if(projections != [], do: ["--projections-json", JSON.encode!(projections)], else: [])

    env = [{"PYTHONPATH", py_root}]

    case System.cmd(obs_py, args, env: env) do
      {data, 0} when byte_size(data) <= 16_777_216 ->
        JSON.decode!(data)

      {_, status} ->
        observation_error(:static_analysis, module, obs_py, {:exit_or_limit, status})
    end
  end

  @snake_to_py %{
    "string" => "str",
    "bytes" => "bytes",
    "i8" => "int",
    "i16" => "int",
    "i32" => "int",
    "i64" => "int",
    "u8" => "int",
    "u16" => "int",
    "u32" => "int",
    "u64" => "int",
    "boolean" => "bool",
    "f32" => "float",
    "f64" => "float",
    "float" => "float",
    "unit" => "None",
    "json" => "Any",
    "handle" => "Any",
    "list" => "list[Any]"
  }

  defp build_mypy_projections(module, policy) when is_map(policy) do
    types = Map.get(policy, :types, %{})
    keywords = Map.get(policy, :keywords, %{})
    conversions = Map.get(policy, :conversions, %{})
    resources = Map.get(policy, :resources, %{})

    res_by_kind =
      Map.new(resources, fn {py_path, %{"kind" => kind}} ->
        qualified = if String.contains?(py_path, "."), do: py_path, else: "#{module}.#{py_path}"
        {kind, qualified}
      end)

    for {route, {inputs, _out}} <- types,
        is_list(route) and hd(route) == module and length(route) in [2, 3],
        Map.get(conversions, route) not in [:retain, :borrow, :list] do
      kw_rules = Map.get(keywords, route, %{})

      kw_types =
        Map.new(kw_rules, fn
          {k, %{"type" => t, "nullable" => true}} -> {k, "#{py_type_expr(t, res_by_kind)} | None"}
          {k, %{"type" => t}} -> {k, py_type_expr(t, res_by_kind)}
          {k, [_, _, nil]} -> {k, "int | None"}
          {k, _} -> {k, "int"}
        end)

      extra_mods =
        (List.wrap(inputs) ++ Map.values(kw_rules))
        |> Enum.flat_map(&collect_handle_modules(&1, res_by_kind))
        |> Enum.uniq()
        |> Enum.reject(&(&1 == module))

      case route do
        [mod, sym] ->
          %{
            "id" => "#{mod}.#{sym}",
            "module" => mod,
            "symbol" => sym,
            "positional" => Enum.map(List.wrap(inputs), &py_type_expr(&1, res_by_kind)),
            "keywords" => kw_types,
            "extra_modules" => extra_mods
          }

        [mod, cls, meth] ->
          %{
            "id" => "#{mod}.#{cls}.#{meth}",
            "module" => mod,
            "symbol" => "#{cls}.#{meth}",
            "receiver" => "#{mod}.#{cls}",
            "positional" => Enum.map(List.wrap(inputs), &py_type_expr(&1, res_by_kind)),
            "keywords" => kw_types,
            "extra_modules" => extra_mods
          }
      end
    end
  end

  defp build_mypy_projections(_, _), do: []

  defp collect_handle_modules(%{"handle" => kind}, res_by_kind) do
    case Map.get(res_by_kind, kind) do
      nil ->
        []

      qualified ->
        parts = String.split(qualified, ".")
        if length(parts) >= 2, do: [parts |> Enum.drop(-1) |> Enum.join(".")], else: []
    end
  end

  defp collect_handle_modules(%{"type" => t}, res_by_kind),
    do: collect_handle_modules(t, res_by_kind)

  defp collect_handle_modules(%{"option" => inner}, res_by_kind),
    do: collect_handle_modules(inner, res_by_kind)

  defp collect_handle_modules(%{"list" => inner}, res_by_kind),
    do: collect_handle_modules(inner, res_by_kind)

  defp collect_handle_modules(%{"map" => inner}, res_by_kind),
    do: collect_handle_modules(inner, res_by_kind)

  defp collect_handle_modules(_, _), do: []

  defp py_type_expr(t, _res_by_kind) when is_binary(t), do: Map.get(@snake_to_py, t, "Any")
  defp py_type_expr(%{"handle" => kind}, res_by_kind), do: Map.get(res_by_kind, kind, "Any")
  defp py_type_expr(%{"list" => inner}, r), do: "list[#{py_type_expr(inner, r)}]"
  defp py_type_expr(%{"map" => inner}, r), do: "dict[str, #{py_type_expr(inner, r)}]"
  defp py_type_expr(%{"option" => inner}, r), do: "#{py_type_expr(inner, r)} | None"
  defp py_type_expr(_, _), do: "Any"

  defp command(exe, args, module) do
    System.cmd(exe, args)
  rescue
    error in ErlangError -> observation_error(:start, module, exe, error.original)
  end

  defp observation_error(stage, module, exe, reason) do
    raise ObservationError, stage: stage, module: module, interpreter: exe, reason: reason
  end

  @doc "Resolve public namespaces, aliases, globs, macros, and cross-crate re-exports via rustdoc JSON + trustfall_rustdoc."
  def rust_inventory(observer, manifest, modules, toolchain \\ nil) do
    manifest = Path.expand(manifest)
    toolchain = toolchain || System.get_env("SNAKEBRIDGE_RUST_TOOLCHAIN")

    for namespace <- Enum.sort(modules) do
      args =
        ["--inspect", "--manifest", manifest, "--namespace", namespace] ++
          if(is_binary(toolchain) and toolchain != "", do: ["--toolchain", toolchain], else: [])

      {json, 0} = System.cmd(observer, args)

      %{"sources" => sources} = inventory = JSON.decode!(json)

      Map.merge(inventory, %{
        "namespace" => namespace,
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

  @doc "Match a reviewed static policy to exact local installation inputs."
  def approved(report, entry, root) do
    policy = %{
      "handler" => entry["handler"],
      "binding_abi" => Map.get(entry, "binding_abi", "snakebridge.owned/3")
    }

    reviewed =
      Map.get(report, :deployment_policy) ||
        Map.take(Map.get(report, :runtime_profile, %{}), ~w(handler binding_abi))

    unless reviewed == policy and SnakeBridge.Compiler.Deployment.hash?(report.plan_id),
      do: raise(ArgumentError, "deployment policy differs from approved plan")

    %{
      plan_id: report.plan_id,
      binding_abi: policy["binding_abi"],
      handler: policy["handler"],
      runtime_profile: Map.get(report, :runtime_profile),
      guest_transport: Path.expand(Map.fetch!(entry, "guest_transport"), root)
    }
  end

  def prepare_runtime(entry, root) do
    launcher = executable(entry, root)
    {_binding, _program, environment} = installation("python", launcher)
    verify_runtime_sources!(Map.fetch!(entry, "runtime_profile"), environment)
    finalize_guest(entry, launcher, root)
  end

  @doc false
  def verify_runtime_sources!(profile, %{"files" => inventory}) do
    unless SnakeBridge.Compiler.Deployment.runtime_profile?(profile) and
             Enum.all?(profile["installed_sources"], fn {path, expected} ->
               Map.get(inventory, path) == expected
             end),
           do: raise(ArgumentError, "reviewed runtime sources differ from installed environment")

    :ok
  end

  def verify_runtime_sources!(_, _),
    do: raise(ArgumentError, "runtime profile requires an inventoried Python installation")

  def finalize_guest(entry, launcher, root) do
    {_binding, program, _environment} = installation(entry["language"], launcher)

    policy =
      case entry["windows_signing"] do
        nil -> nil
        path when is_binary(path) -> path |> Path.expand(root) |> bounded!() |> JSON.decode!()
        value -> value
      end

    case SnakeBridge.Observer.Signing.finalize(program, policy, entry["language"]) do
      :ok ->
        :ok

      {:ok, receipt} ->
        IO.puts(SnakeBridge.Compiler.Identity.ordered_json(%{"signature_receipt" => receipt}))
    end

    {launcher, fingerprint(program)}
  end

  @doc "Seal portable reviewed evidence, bind the prepared installation, then publish its pin."
  def seal(language, launcher, executable_sha, wrapper, exports, approved, root \\ nil)
      when language in ["python", "rust"] do
    unless Path.type(launcher) == :absolute and
             (is_binary(executable_sha) and Regex.match?(~r/\A[0-9a-f]{64}\z/, executable_sha)),
           do: raise(ArgumentError, "invalid prepared executable")

    unless is_map(approved) and
             Enum.sort(Map.keys(approved)) == [
               :binding_abi,
               :guest_transport,
               :handler,
               :plan_id,
               :runtime_profile
             ] and
             SnakeBridge.Compiler.Deployment.hash?(approved.plan_id) and
             SnakeBridge.Compiler.Deployment.policy?(
               language,
               approved.binding_abi,
               approved.handler
             ) and
             is_binary(approved.guest_transport) and
             Path.type(approved.guest_transport) == :absolute,
           do: raise(ArgumentError, "missing approved plan/profile/installation policy")

    files =
      if SnakeBridge.Compiler.Deployment.generated?(approved.handler) do
        files = %{"wrapper.ex" => bounded!(wrapper), "exports.json" => bounded!(exports)}

        unless byte_size(files["exports.json"]) in 1..1_048_576,
          do: raise(ArgumentError, "export table limit")

        files
      else
        unless is_nil(wrapper) and is_nil(exports) and is_binary(root),
          do: raise(ArgumentError, "runtime profile file set")

        %{}
      end

    {:ok, %{type: :regular, size: transport_size}} = File.lstat(approved.guest_transport)
    unless transport_size in 1..65_536, do: raise(ArgumentError, "installation transport limit")

    {binding, program, environment} = installation(language, launcher)

    if SnakeBridge.Compiler.Deployment.generated?(approved.handler) do
      unless is_nil(approved.runtime_profile),
        do: raise(ArgumentError, "generated runtime-profile conflict")
    else
      profile = approved.runtime_profile

      unless profile["handler"] == approved.handler and
               profile["binding_abi"] == approved.binding_abi,
             do: raise(ArgumentError, "runtime profile changed after review")

      verify_runtime_sources!(profile, environment)
    end

    actual = fingerprint(program)

    unless executable_sha == actual,
      do: raise(ArgumentError, "prepared executable changed")

    manifest =
      SnakeBridge.Compiler.Identity.ordered_json(%{
        "schema" => SnakeBridge.Compiler.Deployment.schema(),
        "contracts" => SnakeBridge.Compiler.Deployment.contracts(approved.binding_abi),
        "provenance" => SnakeBridge.Compiler.Deployment.provenance(approved.plan_id),
        "handler" => approved.handler,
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
    binding =
      Map.merge(binding, %{
        "manifest_sha256" => pin,
        "guest_transport" => approved.guest_transport
      })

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
    do: {%{"launcher" => launcher, "pyvenv_cfg" => nil}, launcher, %{}}

  defp installation("python", launcher) do
    {:ok, root} = SnakeBridge.Observer.python_path()
    script = Path.join(root, "installation.py")

    data =
      case System.cmd(launcher, ["-I", "-B", script, launcher]) do
        {bytes, 0} -> bytes
        {_, code} -> raise ArgumentError, "Python installation inventory failed (exit #{code})"
      end

    %{"program" => program, "environment" => environment} = binding = JSON.decode!(data)
    {Map.drop(binding, ["program", "environment"]), program, environment}
  end

  defp bounded!(path) do
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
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
