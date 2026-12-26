defmodule Mix.Tasks.Snakebridge.Bind do
  @moduledoc "Binds a reviewed observation to generated client operations."
  use Mix.Task
  alias SnakeBridge.Compiler.{Identity, Surface}
  alias SnakeBridge.Observer.Cargo
  @shortdoc "Generate documented Python and Rust bindings from a trusted library list"

  def run(args) do
    Mix.Task.run("compile")

    {flags, paths} =
      OptionParser.parse!(args, strict: [full: :boolean, plan: :boolean, expect_plan: :string])

    mode = if flags[:full], do: :full, else: :preferred

    case {flags[:plan], paths} do
      {true, [manifest]} ->
        case Surface.plan(inputs(manifest, mode), mode) do
          {:ok, review} ->
            Mix.shell().info(JSON.encode!(Surface.review(review)))

          {:error, reason} ->
            Mix.raise("Planning failed #{inspect(reason)}")
        end

      {nil, [manifest, directory]} ->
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
          "mix snakebridge.bind LIBRARIES.json (--plan | NEW_DIRECTORY [--expect-plan ID]) [--full]"
        )
    end
  end

  defp inputs(manifest, mode) do
    libraries = read_json(manifest)

    unless is_list(libraries) and length(libraries) in 1..128,
      do: Mix.raise("Invalid library list")

    Enum.map(libraries, &library(&1, Path.dirname(manifest), mode))
  end

  defp library(%{"profile" => "linked", "language" => language} = entry, root, _) do
    tool =
      case language do
        "python" -> if(match?({:win32, _}, :os.type()), do: "python.exe", else: "python3")
        "rust" -> "snakebridge-rust-observer"
      end

    spec = SnakeBridge.Observer.Linked.library(entry, executable(entry, tool, root), root)

    Enum.reduce([:preferred, :exclude, :public_api], spec, fn key, acc ->
      field = Atom.to_string(key)
      if Map.has_key?(entry, field), do: Map.put(acc, key, entry[field]), else: acc
    end)
  end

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

  defp observe(:rust, %{"cargo_metadata" => file} = entry, root, _) do
    metadata = read_json(Path.expand(file, root))

    case Cargo.resolve(metadata, entry, root) do
      {:ok, crate, source, evidence} ->
        executable(entry, "snakebridge-rust-observer", root)
        |> run_observer(["--source", source, crate])
        |> Map.put("resolution", evidence)

      {:error, reason} ->
        Mix.raise("Cargo inventory failed #{inspect(reason)}")
    end
  end

  defp observe(:rust, %{"package" => package, "source" => source} = entry, root, _) do
    run_observer(
      executable(entry, "snakebridge-rust-observer", root),
      ["--source", Path.expand(source, root), package]
    )
  end

  defp executable(%{"executable" => path}, _, root), do: Path.expand(path, root)

  defp executable(_, name, _),
    do: System.find_executable(name) || Mix.raise("Missing tool #{name}")

  defp run_observer(executable, args) do
    case System.cmd(executable, args) do
      {data, 0} when byte_size(data) <= 16_777_216 -> JSON.decode!(data)
      _ -> Mix.raise("Observer failed or exceeded output limit")
    end
  end

  defp read_json(path) do
    if File.stat!(path).size > 16_777_216, do: Mix.raise("Input limit")
    path |> File.read!() |> JSON.decode!()
  end
end
