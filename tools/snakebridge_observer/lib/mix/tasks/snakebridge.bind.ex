defmodule Mix.Tasks.Snakebridge.Bind do
  use Mix.Task
  @shortdoc "Generate documented Python and Rust bindings from a trusted library list"

  def run(args) do
    Mix.Task.run("compile")
    {flags, paths} = OptionParser.parse!(args, strict: [full: :boolean])
    mode = if flags[:full], do: :full, else: :preferred
    case paths do
      [manifest, directory] ->
        libraries = read_json(manifest)
        unless is_list(libraries) and length(libraries) in 1..128, do: Mix.raise("Invalid library list")
        specs = Enum.map(libraries, &library(&1, Path.dirname(manifest), mode))
        case SnakeBridge.Build.libraries(specs, directory, mode) do
          {:ok, report} -> Mix.shell().info("Generated #{length(report.files)} files in #{directory}")
          {:error, reason} -> Mix.raise("Generation failed: #{inspect(reason)}")
        end
      _ -> Mix.raise("mix snakebridge.bind LIBRARIES.json NEW_DIRECTORY [--full]")
    end
  end

  defp library(%{"language" => language, "module" => module} = entry, root, mode) do
    lang = case language do
      "rust" -> :rust
      "python" -> :python
      _ -> Mix.raise("Unsupported frontend")
    end
    observation = case entry do
      %{"inventory" => path} -> read_json(Path.expand(path, root))
      _ -> observe(lang, entry, root, mode)
    end
    %{language: lang, module: module, observation: observation}
  end

  defp observe(:python, %{"package" => package} = entry, root, mode) do
    python = executable(entry, "python3", root)
    {:ok, path} = SnakeBridge.Observer.python_path()
    args = ["--module", package, "--surface", Atom.to_string(mode)]
    run_observer(python, SnakeBridge.Env.bundled_args([{path, "snakebridge_observe"}], [],
                                                   "snakebridge_observe", args))
  end

  defp observe(:rust, %{"package" => package, "source" => source} = entry, root, _) do
    run_observer(executable(entry, "snakebridge-rust-observer", root),
                 ["--source", Path.expand(source, root), package])
  end

  defp executable(%{"executable" => path}, _, root), do: Path.expand(path, root)
  defp executable(_, name, _), do: System.find_executable(name) || Mix.raise("Missing tool #{name}")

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
