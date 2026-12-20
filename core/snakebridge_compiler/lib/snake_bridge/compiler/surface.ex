defmodule SnakeBridge.Compiler.Surface do
  @moduledoc """
  Select preferred or full exports from an approved inventory. Never discover
  modules by loading user code inside the compiler. Coverage is explicit.
  """
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Bindings, Observation}

  def generate(libraries, mode \\ :preferred)
  def generate(libraries, mode) when mode in [:preferred, :full] do
    with true <- libraries != [] and Observation.bounded_list?(libraries, 128),
         {:ok, builds} <- Observation.collect(libraries, &library(&1, mode)),
         files = Enum.flat_map(builds, &(&1.elixir ++ &1.guest)),
         paths = Enum.map(files, &String.downcase(&1.path)),
         true <- length(paths) == length(Enum.uniq(paths)) do
      {:ok, builds}
    else
      false -> {:error, :invalid_inventory_or_duplicate_path}
      error -> error
    end
  end
  def generate(_, _), do: {:error, :invalid_surface}

  defp library(%{language: lang, module: mod, observation: obs} = lib, mode)
       when lang in [:python, :rust] and is_map(obs) do
    with true <- Compiler.module?(mod),
         {:ok, candidates} <- inventory(lang, obs, mod),
         {:ok, selected} <- select(lib, candidates, mode),
         opts = if(lang == :rust, do: [module: mod], else: [namespace: mod]),
         {:ok, build} <- Bindings.generate(lang, obs, selected, opts) do
      report = %{language: lang, module: mod, mode: mode, interface: build.interface,
                 coverage: Map.get(obs, "coverage", "supplied_inventory"),
                 omitted: Enum.map(candidates -- selected, & &1.name),
                 failures: Map.get(obs, "failures", [])}
      {:ok, Map.put(build, :report, report)}
    else
      false -> {:error, :invalid_namespace}
      error -> error
    end
  end
  defp library(_, _), do: {:error, :invalid_library}

  defp select(%{preferred: explicit}, _, :preferred) when is_list(explicit) and explicit != [],
    do: {:ok, explicit}
  defp select(_, candidates, mode) do
    chosen = Enum.filter(candidates, &(mode == :full or &1.root))
    if chosen == [], do: {:error, :empty_surface}, else: {:ok, chosen}
  end

  defp inventory(:python, obs, mod) do
    with {:ok, symbols} <- Compiler.normalize(obs) do
      entries = for %{kind: kind, identity: [package | path]} <- symbols, kind != nil do
        %{module: mod, identity: [package | path], name: export(path),
          root: length(path) == 1 and kind != :get and package == Map.get(obs, "root", package)}
      end
      {:ok, entries}
    end
  end

  defp inventory(:rust, %{"functions" => functions}, _) when is_map(functions) do
    entries = for path <- Enum.sort(Map.keys(functions)) do
      [_crate | segments] = String.split(path, "::")
      %{name: export(segments), path: path, root: length(segments) == 1}
    end
    {:ok, entries}
  end
  defp inventory(_, _, _), do: {:error, :invalid_inventory}

  defp export(path) do
    name = path |> Enum.map_join("_", &Macro.underscore/1)
    if Compiler.name?(name), do: name, else: "api_" <> name
  end
end
