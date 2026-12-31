defmodule Mix.Tasks.Snakebridge.Bind do
  @moduledoc "Binds a reviewed observation to generated client operations."
  use Mix.Task
  alias SnakeBridge.Compiler.{Identity, Surface}
  alias SnakeBridge.Observer.Linked
  @shortdoc "Generate documented Python and Rust bindings from a trusted library list"

  def run(args) do
    parsed = parse!(args)
    SnakeBridge.Observer.Operation.run!("snakebridge.bind", fn -> execute(parsed) end)
  end

  @doc false
  def parse!(args) do
    {flags, paths} =
      OptionParser.parse!(args,
        strict: [full: [:boolean, :keep], prepare: [:boolean, :keep], plan: [:boolean, :keep], expect_plan: [:string, :keep],
          command_output: [:string, :keep], tool_receipt: [:string, :keep]]
      )

    true = length(flags) == length(Enum.uniq_by(flags, &elem(&1, 0)))
    true = is_binary(flags[:tool_receipt]) and is_binary(flags[:command_output])
    for key <- [:full, :plan, :prepare], Keyword.has_key?(flags, key), do: true = flags[key] == true
    case {flags[:plan], flags[:prepare], paths} do
      {true, nil, [_]} -> true = is_nil(flags[:expect_plan])
      {nil, true, [_, _]} -> true = is_binary(flags[:expect_plan])
      {nil, nil, [_, _]} -> :ok
      _ -> raise ArgumentError, "invalid binding mode or input paths"
    end
    {flags, paths}
  end

  defp execute({flags, paths}) do
    Mix.Task.run("compile")

    SnakeBridge.Observer.Command.configure_receipt!(Path.expand(flags[:tool_receipt]), Path.expand(flags[:command_output]))

    mode = if flags[:full], do: :full, else: :preferred

    case {flags[:plan], flags[:prepare], paths} do
      {nil, true, [manifest, directory]} ->
        if !flags[:expect_plan], do: Mix.raise("--prepare requires --expect-plan ID from --plan")
        prepare(manifest, Path.expand(directory), mode, flags[:expect_plan])

      {true, nil, [manifest]} ->
        case Surface.plan(inputs(manifest, mode), mode) do
          {:ok, review} ->
            Mix.shell().info(SnakeBridge.Compiler.Identity.ordered_json(Surface.review(review)))

          {:error, reason} ->
            Mix.raise("Planning failed #{inspect(reason)}")
        end

      {nil, nil, [manifest, directory]} ->
        case SnakeBridge.Build.libraries(
               inputs(manifest, mode),
               directory,
               mode,
               flags[:expect_plan]
             ) do
          {:ok, report} ->
            Mix.shell().info("Generated #{length(report.files)} files in #{directory}")

          {:error, reason} ->
            Mix.raise("Generation failed #{inspect(reason)}")
        end

      _ ->
        Mix.raise(
          "mix snakebridge.bind LIBRARIES.json (--plan | DIRECTORY [--expect-plan ID [--prepare]]) [--full]"
        )
    end
  rescue
    e in [ArgumentError, File.Error, Linked.ObservationError, ErlangError] ->
      Mix.raise(Exception.message(e))
  end

  defp prepare(manifest, dir, mode, pin) do
    entries = entries(manifest)
    root = Path.dirname(Path.expand(manifest))

    for entry <- entries do
      unless entry["profile"] in ["linked", "runtime"] and
               (entry["language"] == "rust" or is_binary(entry["environment"]) or
                  is_binary(entry["executable"])),
             do:
               Mix.raise(
                 "--prepare needs linked entries with an explicit Python environment or Rust manifest"
               )
    end

    specs = Enum.map(entries, &library(&1, root, mode))

    compile = fn
      %{report: %{kind: "runtime_profile"} = report, elixir: [], guest: []} ->
        entry = Enum.find(entries, &(&1["module"] == report.module))
        {entry, Linked.prepare_runtime(entry, root), nil, nil, Linked.approved(report, entry, root)}
      %{report: report, elixir: [wrapper], guest: [exports | source]} ->
        entry = Enum.find(entries, &(&1["module"] == report.module))
        native = fn artifact -> Path.join([dir, "native", artifact.path]) end
        {launcher, _pre_sign_hash} = Linked.build_guest(entry, root, Enum.map(source, native), report)
        launcher = Linked.finalize_guest(entry, launcher, root)
        {entry, launcher, Path.join([dir, "lib", wrapper.path]), native.(exports), Linked.approved(report, entry, root)}
    end

    case SnakeBridge.Build.prepare(specs, dir, mode, pin, compile) do
      {:ok, targets} ->
        for {entry, {launcher, digest}, wrapper, exports, approved} <- targets do
          releases = Path.join(dir <> ".releases", entry["module"])
          Linked.seal(entry["language"], launcher, digest, wrapper, exports, approved, releases)
          deployment = File.read!(Path.join(releases, entry["language"] <> ".pin"))
          release = if exports, do: :crypto.hash(:sha256, File.read!(exports)) |> Base.encode16(case: :lower),
            else: SnakeBridge.Compiler.Deployment.runtime_release(approved.plan_id)
          Mix.shell().info(Identity.ordered_json(%{module: entry["module"], release_id: release,
            deployment_sha256: deployment, releases: releases}))
        end

      {:error, reason} ->
        Mix.raise(
          "Preparation failed #{inspect(reason)}. Check --plan and use a fresh directory for changed source."
        )
    end
  end

  defp inputs(manifest, mode),
    do: Enum.map(entries(manifest), &library(&1, Path.dirname(manifest), mode))

  defp entries(manifest) do
    libraries = read_json(manifest)

    unless is_list(libraries) and length(libraries) in 1..128,
      do: Mix.raise("Invalid library list")

    libraries
  end

  defp library(%{"profile" => "runtime", "language" => "python", "module" => module,
      "runtime_profile" => policy} = entry, _root, _) do
    if entry["handler"] != policy["handler"] or entry["binding_abi"] != policy["binding_abi"],
      do: Mix.raise("Runtime profile policy mismatch")
    %{language: :python, module: module, runtime_profile: policy}
  end

  defp library(%{"profile" => "linked", "preferred" => _}, _, :full),
    do: Mix.raise("Remove --full to honor the linked preferred selection")

  defp library(%{"profile" => "linked"} = entry, root, _),
    do: SnakeBridge.Observer.Linked.library(entry, root)

  defp library(%{"language" => language, "module" => module} = entry, root, mode) do
    lang =
      case language do
        "rust" -> :rust
        "python" -> :python
        _ -> Mix.raise("Unsupported frontend")
      end

    observation =
      observation(lang, entry, root, mode)

    declared = Map.get(entry, "library_origin", observation["library_origin"])

    if Identity.reconcile_origin(observation["library_origin"], declared) !=
         :ok,
       do: Mix.raise("Invalid or conflicting library origin")

    observation =
      if declared, do: Map.put(observation, "library_origin", declared), else: observation

    spec = %{
      language: lang,
      module: module,
      observation: observation,
      exclude: Map.get(entry, "exclude", [])
    }

    spec =
      if Map.has_key?(entry, "public_api"),
        do: Map.put(spec, :public_api, entry["public_api"]),
        else: spec

    if Map.has_key?(entry, "preferred"),
      do: Map.put(spec, :preferred, entry["preferred"]),
      else: spec
  end

  defp observation(lang, entry, root, mode) do
    case entry do
      %{"inventory" => path} -> read_json(Path.expand(path, root))
      _ -> observe(lang, entry, root, mode)
    end
  end

  defp observe(:python, %{"package" => package} = entry, root, mode) do
    python = executable(entry, "python3", root)
    {:ok, path} = SnakeBridge.Observer.python_path()
    args = ["--module", package, "--surface", Atom.to_string(mode)]

    args =
      case entry do
        %{"source" => source} ->
          args ++ ["--source", Path.expand(source, root)]

        %{"runtime_observation" => true} ->
          args

        _ ->
          Mix.raise(
            "Supply a recorded inventory, source or explicit runtime_observation approval"
          )
      end

    run_observer(
      python,
      SnakeBridge.Env.bundled_args(
        [{path, "snakebridge_observe"}],
        [],
        "snakebridge_observe",
        args
      )
    )
  end

  defp observe(:rust, %{"manifest" => manifest, "namespace" => namespace} = entry, root, _) do
    if Map.has_key?(entry, "toolchain"), do: Mix.raise("select exact native compiler routes with the tool options")
    [inventory] = Linked.rust_inventory(Linked.executable(entry, root),
      Path.expand(manifest, root), [namespace])
    inventory
  end

  defp observe(:rust, _, _, _),
    do:
      Mix.raise(
        "Rust observation requires a Cargo manifest and namespace (or recorded inventory)"
      )

  defp executable(%{"executable" => path}, _, root), do: Path.expand(path, root)

  defp executable(_, name, _),
    do: System.find_executable(name) || Mix.raise("Missing tool #{name}")

  defp run_observer(executable, args) do
    case {SnakeBridge.Observer.Command.python_observer!(executable, args, timeout: 600_000).output, 0} do
      {data, 0} when byte_size(data) <= 16_777_216 -> JSON.decode!(data)
      _ -> Mix.raise("Observer failed or exceeded output limit")
    end
  end

  defp read_json(path) do
    %{type: :regular, size: size} = File.lstat!(path)
    if size > 16_777_216, do: Mix.raise("Input limit")
    File.open!(path, [:read, :binary], fn io ->
      bytes = IO.binread(io, 16_777_217)
      unless is_binary(bytes) and byte_size(bytes) == size, do: Mix.raise("Input changed during bounded read")
      {value, _, ""} = :json.decode(bytes, nil, %{null: nil, object_start: fn _ -> %{} end,
        object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
        object_finish: fn object, acc -> {object, acc} end})
      value
    end)
  end
end
