defmodule SnakeBridge.Build do
  @moduledoc """
  Explicit filesystem shell around the pure compiler. Inputs are bounded,
  uncompressed external-term files containing data, decoded with `:safe`.

  Generation always creates a new directory. Source files are immutable, and a
  manifest is committed last by same-directory rename. Readers must verify and
  pin that directory before adding it to ordinary `elixirc_paths`. There is no
  mutable current pointer, automatic compiler hook, stale-file deletion or
  cross-VM lock whose owner could disappear. A failed writer leaves an unusable
  partial directory; another writer must use a new destination.
  """
  alias SnakeBridge.Compiler
  @input_limit 16_777_216
  @manifest "generation.etf"

  def generate(observation_path, selection_path, destination, opts \\ []) do
    with {:ok, observations} <- read_data(observation_path),
         {:ok, selections} <- read_data(selection_path),
         {:ok, symbols} <- Compiler.normalize(observations),
         {:ok, environment} <- Compiler.environment(observations),
         {:ok, selected} <- selections(selections),
         {:ok, plan} <- Compiler.plan(symbols, selected, identity_options(opts, observations, selections)),
         {:ok, artifacts} <- Compiler.emit(plan),
         :ok <- create_destination(destination),
         :ok <- write_artifacts(destination, artifacts) do
      manifest = %{
        "schema" => "snakebridge.generation/2",
        "compiler_id" => Compiler.semantic_id(),
        "runtime_abi" => Compiler.runtime_abi(),
        "generation_id" => Compiler.generation_id(plan),
        "plan_sha256" => Compiler.plan_digest(plan),
        "options_sha256" => digest(:erlang.term_to_binary(Enum.sort(opts), [:deterministic])),
        "namespace" => Keyword.get(opts, :namespace),
        "environment" => environment,
        "observations_sha256" => digest(:erlang.term_to_binary(observations, [:deterministic])),
        "selections_sha256" => digest(:erlang.term_to_binary(selections, [:deterministic])),
        "files" => Enum.map(artifacts, fn artifact ->
          %{"path" => artifact.path, "module" => artifact.module,
            "exports" => Enum.map(artifact.exports, &Tuple.to_list/1),
            "sha256" => digest(artifact.source)}
        end)
      }
      temporary = Path.join(destination, ".generation.pending")
      with :ok <- File.write(temporary, :erlang.term_to_binary(manifest, [:deterministic]), [:binary, :exclusive]),
           :ok <- File.rename(temporary, Path.join(destination, @manifest)) do
        {:ok, manifest}
      end
    end
  end

  def verify(destination, opts \\ []) do
    with {:ok, %{"schema" => "snakebridge.generation/2", "files" => files} = manifest} <- read_data(Path.join(destination, @manifest)),
         true <- is_list(files) and length(files) <= 4096,
         {:ok, _environment} <- Compiler.environment(manifest),
         :ok <- manifest_identity(manifest),
         :ok <- manifest_files(files),
         :ok <- verify_file_set(destination, files),
         :ok <- verify_files(destination, files),
         :ok <- verify_context(manifest, opts) do
      {:ok, manifest}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_generation_manifest}
    end
  end

  defp verify_context(_manifest, []), do: :ok
  defp verify_context(manifest, opts) when is_list(opts) do
    if Keyword.keyword?(opts) and Enum.sort(Keyword.keys(opts)) == [:observations, :selections] do
      with {:ok, observations} <- read_data(Keyword.fetch!(opts, :observations)),
           {:ok, selections} <- read_data(Keyword.fetch!(opts, :selections)),
           {:ok, environment} <- Compiler.environment(observations) do
        cond do
          digest(:erlang.term_to_binary(observations, [:deterministic])) != manifest["observations_sha256"] or
              environment != Map.get(manifest, "environment", "unknown") ->
            {:error, :observation_context_changed}
          digest(:erlang.term_to_binary(selections, [:deterministic])) != manifest["selections_sha256"] ->
            {:error, :selection_context_changed}
          true -> :ok
        end
      end
    else
      {:error, :invalid_verification_context}
    end
  end
  defp verify_context(_, _), do: {:error, :invalid_verification_context}

  def verify_reproducibility(destination, observation_path, selection_path, opts \\ []) do
    with {:ok, manifest} <- verify(destination, observations: observation_path, selections: selection_path),
         {:ok, observations} <- read_data(observation_path),
         {:ok, selections} <- read_data(selection_path),
         {:ok, symbols} <- Compiler.normalize(observations),
         {:ok, selected} <- selections(selections),
         {:ok, plan} <- Compiler.plan(symbols, selected, identity_options(opts, observations, selections)),
         {:ok, artifacts} <- Compiler.emit(plan) do
      if manifest["compiler_id"] == Compiler.semantic_id() and
           manifest["runtime_abi"] == Compiler.runtime_abi() and
           manifest["plan_sha256"] == Compiler.plan_digest(plan) and
           manifest["generation_id"] == Compiler.generation_id(plan) and
           manifest["options_sha256"] == digest(:erlang.term_to_binary(Enum.sort(opts), [:deterministic])) and
           manifest["files"] == Enum.map(artifacts, fn artifact ->
             %{"path" => artifact.path, "module" => artifact.module,
               "exports" => Enum.map(artifact.exports, &Tuple.to_list/1), "sha256" => digest(artifact.source)}
           end), do: :ok, else: {:error, :generation_not_reproducible}
    end
  end

  def read_data(path) do
    with {:ok, stat} <- File.stat(path),
         true <- stat.type == :regular and stat.size <= @input_limit,
         {:ok, bytes} <- File.read(path),
         true <- byte_size(bytes) <= @input_limit and uncompressed?(bytes) do
      try do
        {:ok, :erlang.binary_to_term(bytes, [:safe])}
      rescue
        ArgumentError -> {:error, {:invalid_data, path}}
      end
    else
      {:error, reason} -> {:error, {:read_failed, path, reason}}
      false -> {:error, {:input_limit_or_format, path}}
    end
  end

  defp uncompressed?(<<131, 80, _::binary>>), do: false
  defp uncompressed?(<<131, _::binary>>), do: true
  defp uncompressed?(_), do: false

  defp selections(values) when is_list(values) do
    SnakeBridge.Compiler.Observation.collect(values, fn
      %{"module" => module, "name" => name, "identity" => identity} = entry ->
        optional = Map.get(entry, "optional", false)
        if is_boolean(optional), do: {:ok, %{module: module, name: name, identity: identity, optional: optional}}, else: {:error, :invalid_selection}
      _ -> {:error, :invalid_selection}
    end)
  end
  defp selections(_), do: {:error, :invalid_selection}

  defp create_destination(destination) do
    case File.mkdir(destination) do
      :ok -> :ok
      {:error, :eexist} -> {:error, :destination_exists}
      {:error, reason} -> {:error, {:create_failed, reason}}
    end
  end

  defp write_artifacts(destination, artifacts) do
    Enum.reduce_while(artifacts, :ok, fn artifact, :ok ->
      path = Path.join(destination, artifact.path)
      result = with :ok <- File.mkdir_p(Path.dirname(path)), do: File.write(path, artifact.source, [:binary, :exclusive])
      case result do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, {:write_failed, artifact.path, reason}}}
      end
    end)
  end

  defp verify_files(destination, files) do
    Enum.reduce_while(files, :ok, fn
      %{"path" => path, "sha256" => expected}, :ok when is_binary(path) and is_binary(expected) ->
        if safe_path?(path) do
          case File.read(Path.join(destination, path)) do
            {:ok, source} ->
              if digest(source) == expected, do: {:cont, :ok}, else: {:halt, {:error, {:hash_mismatch, path}}}
            {:error, reason} -> {:halt, {:error, {:read_failed, path, reason}}}
          end
        else
          {:halt, {:error, :invalid_generation_path}}
        end
      _, _ -> {:halt, {:error, :invalid_generation_manifest}}
    end)
  end

  defp safe_path?(path), do: Path.type(path) == :relative and Enum.all?(Path.split(path), &(&1 not in [".", ".."]))

  defp manifest_identity(manifest) do
    keys = ~w(generation_id plan_sha256 options_sha256 observations_sha256 selections_sha256)
    if is_binary(manifest["compiler_id"]) and manifest["runtime_abi"] == Compiler.runtime_abi() and
         Enum.all?(keys, fn key -> is_binary(manifest[key]) and Regex.match?(~r/^[0-9a-f]{64}$/, manifest[key]) end),
      do: :ok, else: {:error, :invalid_generation_manifest}
  end

  defp manifest_files(files) do
    if Enum.all?(files, fn
      %{"path" => path, "sha256" => digest} when is_binary(path) and is_binary(digest) -> safe_path?(path)
      _ -> false
    end), do: :ok, else: {:error, :invalid_generation_manifest}
  end

  defp verify_file_set(destination, files) do
    expected = [@manifest | Enum.map(files, & &1["path"])] |> Enum.sort()
    with {:ok, actual} <- tree(destination, "", 0) do
      if Enum.sort(actual) == expected, do: :ok, else: {:error, :generation_file_set_changed}
    end
  end

  defp tree(_root, _relative, depth) when depth > 32, do: {:error, :generation_tree_limit}
  defp tree(root, relative, depth) do
    with {:ok, names} <- File.ls(Path.join(root, relative)),
         true <- length(names) <= 8192 do
      Enum.reduce_while(names, {:ok, []}, fn name, {:ok, acc} ->
        child = if relative == "", do: name, else: Path.join(relative, name)
        result = case File.lstat(Path.join(root, child)) do
          {:ok, %{type: :regular}} -> {:ok, [child]}
          {:ok, %{type: :directory}} -> tree(root, child, depth + 1)
          {:ok, _} -> {:error, :generation_symlink_or_special_file}
          {:error, reason} -> {:error, {:read_failed, child, reason}}
        end
        case result do
          {:ok, paths} when length(paths) + length(acc) <= 8192 -> {:cont, {:ok, paths ++ acc}}
          {:ok, _} -> {:halt, {:error, :generation_tree_limit}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      false -> {:error, :generation_tree_limit}
      {:error, reason} -> {:error, {:read_failed, relative, reason}}
    end
  end

  defp identity_options(opts, observations, selections) do
    identity = digest(:erlang.term_to_binary({observations, selections}, [:deterministic]))
    Keyword.put(opts, :input_identity, identity)
  end
  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
