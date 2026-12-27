defmodule SnakeBridge.Build do
  @moduledoc """
  Explicit filesystem shell around the pure compiler. Inputs are bounded,
  uncompressed external-term files containing data, decoded with `:safe`.

  Generation always creates a new directory. Source files are immutable, and a
  manifest is committed last by same-directory rename. Readers must verify and
  pin that directory before adding it to ordinary `elixirc_paths`. There is no
  mutable current pointer, automatic compiler hook, stale-file deletion or
  cross-VM lock whose owner could disappear. The destination appears only after the complete private tree is ready.
  """
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Frontend, Observation}
  @doc "Resolve an application-selected adapter before entering the compiler."
  def frontend(language, module) when is_atom(module) do
    with {:module, ^module} <- Code.ensure_loaded(module),
         facts = %{language: language, module: module, exports: module.module_info(:exports)},
         {:ok, ^module} <- Frontend.select(language, facts) do
      {:ok, facts}
    else
      _ -> {:error, :unsupported_frontend}
    end
  end

  @input_limit 16_777_216
  @manifest "generation.etf"

  def generate(observation_path, selection_path, destination, opts \\ []) do
    publish(destination, fn stage ->
      generate_at(observation_path, selection_path, stage, opts)
    end)
  end

  defp generate_at(observation_path, selection_path, destination, opts) do
    with :ok <- publication_options(opts),
         {:ok, observations} <- read_data(observation_path),
         {:ok, selections} <- read_data(selection_path),
         :ok <-
           Compiler.Identity.reconcile_origin(
             observations["library_origin"],
             Keyword.get(opts, :library_origin, observations["library_origin"])
           ),
         {:ok, symbols} <- Compiler.normalize(observations),
         {:ok, environment} <- Compiler.environment(observations),
         {:ok, selected} <- selections(selections),
         {:ok, plan} <-
           Compiler.plan(symbols, selected, identity_options(opts, observations, selections)),
         {:ok, artifacts} <- Compiler.emit(plan),
         :ok <- write_artifacts(destination, artifacts) do
      manifest = %{
        "schema" => "snakebridge.generation/2",
        "compiler_id" => Compiler.semantic_id(),
        "runtime_abi" => Compiler.runtime_abi(),
        "generation_id" => Compiler.generation_id(plan),
        "interface_sha256" => Compiler.interface_digest(plan),
        "plan_sha256" => Compiler.plan_digest(plan),
        "plan_encoding" => Compiler.plan_encoding(),
        "options_sha256" =>
          digest(:erlang.term_to_binary(Compiler.canonical_options(opts), [:deterministic])),
        "namespace" => Keyword.get(opts, :namespace),
        "environment" => environment,
        "observations_sha256" => digest(:erlang.term_to_binary(observations, [:deterministic])),
        "selections_sha256" => digest(:erlang.term_to_binary(selections, [:deterministic])),
        "files" => artifact_files(artifacts)
      }

      temporary = Path.join(destination, ".generation.pending")

      with :ok <-
             File.write(temporary, :erlang.term_to_binary(manifest, [:deterministic]), [
               :binary,
               :exclusive
             ]),
           :ok <- File.rename(temporary, Path.join(destination, @manifest)) do
        {:ok, manifest}
      end
    end
  end

  def verify(destination, opts \\ []) do
    with {:ok, %{"schema" => "snakebridge.generation/2", "files" => files} = manifest} <-
           read_data(Path.join(destination, @manifest)),
         true <- is_list(files) and length(files) <= 4096,
         {:ok, _environment} <- Compiler.environment(manifest),
         :ok <- manifest_identity(manifest),
         :ok <- manifest_files(files, manifest["namespace"]),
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

  defp verify_context(manifest, manifest_sha256: expected) when is_binary(expected) do
    if digest(:erlang.term_to_binary(manifest, [:deterministic])) == expected,
      do: :ok,
      else: {:error, :manifest_identity_mismatch}
  end

  defp verify_context(manifest, opts) when is_list(opts) do
    if Keyword.keyword?(opts) and Enum.sort(Keyword.keys(opts)) == [:observations, :selections] do
      with {:ok, observations} <- read_data(Keyword.fetch!(opts, :observations)),
           {:ok, selections} <- read_data(Keyword.fetch!(opts, :selections)),
           {:ok, environment} <- Compiler.environment(observations) do
        check_context(manifest, observations, selections, environment)
      end
    else
      {:error, :invalid_verification_context}
    end
  end

  defp verify_context(_, _), do: {:error, :invalid_verification_context}

  defp check_context(manifest, observations, selections, environment) do
    cond do
      digest(:erlang.term_to_binary(observations, [:deterministic])) !=
        manifest["observations_sha256"] or
          environment != Map.get(manifest, "environment", "unknown") ->
        {:error, :observation_context_changed}

      digest(:erlang.term_to_binary(selections, [:deterministic])) !=
          manifest["selections_sha256"] ->
        {:error, :selection_context_changed}

      true ->
        :ok
    end
  end

  def verify_reproducibility(destination, observation_path, selection_path, opts \\ []) do
    with :ok <- publication_options(opts),
         {:ok, manifest} <-
           verify(destination, observations: observation_path, selections: selection_path),
         {:ok, observations} <- read_data(observation_path),
         {:ok, selections} <- read_data(selection_path),
         :ok <-
           Compiler.Identity.reconcile_origin(
             observations["library_origin"],
             Keyword.get(opts, :library_origin, observations["library_origin"])
           ),
         {:ok, symbols} <- Compiler.normalize(observations),
         {:ok, selected} <- selections(selections),
         {:ok, plan} <-
           Compiler.plan(symbols, selected, identity_options(opts, observations, selections)),
         {:ok, artifacts} <- Compiler.emit(plan) do
      if manifest["compiler_id"] == Compiler.semantic_id() and
           manifest["runtime_abi"] == Compiler.runtime_abi() and
           manifest["plan_sha256"] == Compiler.plan_digest(plan) and
           manifest["interface_sha256"] == Compiler.interface_digest(plan) and
           manifest["generation_id"] == Compiler.generation_id(plan) and
           manifest["options_sha256"] ==
             digest(:erlang.term_to_binary(Compiler.canonical_options(opts), [:deterministic])) and
           manifest["files"] ==
             artifact_files(artifacts), do: :ok, else: {:error, :generation_not_reproducible}
    end
  end

  defp artifact_files(artifacts) do
    Enum.map(artifacts, fn artifact ->
      %{
        "path" => artifact.path,
        "module" => artifact.module,
        "exports" => Enum.map(artifact.exports, &Tuple.to_list/1),
        "sha256" => digest(artifact.source)
      }
    end)
  end

  def read_data(path) do
    with {:ok, stat} <- File.stat(path),
         true <- stat.type == :regular and stat.size <= @input_limit,
         {:ok, bytes} <- bounded_read(path, @input_limit),
         true <- byte_size(bytes) == stat.size and uncompressed?(bytes) do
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

  @doc false
  def bounded_read(path, limit) do
    with {:ok, file} <- File.open(path, [:read, :binary]) do
      try do
        case IO.binread(file, limit + 1) do
          bytes when is_binary(bytes) and byte_size(bytes) <= limit -> {:ok, bytes}
          :eof -> {:ok, ""}
          {:error, reason} -> {:error, reason}
          _ -> {:error, :input_limit}
        end
      after
        File.close(file)
      end
    end
  end

  defp uncompressed?(<<131, 80, _::binary>>), do: false
  defp uncompressed?(<<131, _::binary>>), do: true
  defp uncompressed?(_), do: false

  defp selections(values) when is_list(values) do
    Observation.collect(values, fn
      %{"module" => module, "name" => name, "identity" => identity} = entry ->
        optional = Map.get(entry, "optional", false)

        if is_boolean(optional),
          do: {:ok, %{module: module, name: name, identity: identity, optional: optional}},
          else: {:error, :invalid_selection}

      _ ->
        {:error, :invalid_selection}
    end)
  end

  defp selections(_), do: {:error, :invalid_selection}

  @doc "Stage one immutable multilingual build with documented clients and guest modules."
  def libraries(libraries, destination, mode \\ :preferred, expected \\ nil) do
    with {:ok, builds} <- Compiler.Surface.generate(libraries, mode, expected) do
      {files, report} = library_files(builds)
      publish(destination, &write_source(&1, files, report))
    end
  end

  @doc "Prepare only source that matches the exact approved generation, including retries."
  def prepare(libraries, destination, mode, expected, compile) when is_binary(expected) do
    with {:ok, builds} <- Compiler.Surface.generate(libraries, mode, expected),
         {files, report} = library_files(builds),
         :ok <- ensure_source(destination, files, report),
         targets = Enum.map(builds, compile),
         :ok <- verify_source(destination, files) do
      {:ok, targets}
    end
  end

  defp ensure_source(destination, files, report) do
    case vacant(destination) do
      :ok ->
        with {:ok, _} <- publish(destination, &write_source(&1, files, report)), do: :ok

      {:error, :destination_exists} ->
        verify_source(destination, files)

      error ->
        error
    end
  end

  defp verify_source(destination, files) do
    paths = Enum.map(files, & &1.path)

    with {:ok, %{type: :directory}} <- File.lstat(destination),
         {:ok, actual} <- tree(destination, "", 0),
         true <- Enum.sort(actual) == Enum.sort(paths) do
      Enum.reduce_while(files, :ok, fn %{path: path, source: source}, :ok ->
        case bounded_read(Path.join(destination, path), byte_size(source)) do
          {:ok, ^source} -> {:cont, :ok}
          _ -> {:halt, {:error, {:generation_changed, path}}}
        end
      end)
    else
      _ -> {:error, :generation_file_set_changed}
    end
  end

  defp library_files(builds) do
    files =
      for build <- builds,
          {folder, artifacts} <- [{"lib", build.elixir}, {"native", build.guest}],
          artifact <- artifacts do
        %{path: Path.join(folder, artifact.path), source: artifact.source}
      end

    report = %{
      libraries: Enum.map(builds, & &1.report),
      files: Enum.map(files, &%{path: &1.path, sha256: digest(&1.source)})
    }

    {files ++ [%{path: "inventory.json", source: Compiler.Identity.ordered_json(report)}], report}
  end

  defp write_source(destination, files, report) do
    with :ok <- write_artifacts(destination, files), do: {:ok, report}
  end

  def publish(destination, build) do
    stage = destination <> ".stage-" <> Base.encode16(:crypto.strong_rand_bytes(12))

    with :ok <- vacant(destination),
         :ok <- File.mkdir_p(Path.dirname(destination)),
         :ok <- File.mkdir(stage) do
      try do
        with {:ok, _} = result <- build.(stage),
             :ok <- complete(stage),
             :ok <- vacant(destination),
             :ok <- commit(stage, destination),
             do: result
      after
        File.rm_rf(stage)
      end
    end
  end

  defp vacant(path) do
    case File.lstat(path) do
      {:error, :enoent} -> :ok
      {:ok, _} -> {:error, :destination_exists}
      {:error, reason} -> {:error, {:create_failed, reason}}
    end
  end

  defp complete(stage) do
    case File.ls(stage) do
      {:ok, []} -> {:error, :empty_publication}
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:create_failed, reason}}
    end
  end

  defp commit(stage, destination) do
    case File.rename(stage, destination) do
      :ok ->
        :ok

      {:error, reason} ->
        case File.lstat(destination) do
          {:ok, _} -> {:error, :destination_exists}
          _ -> {:error, {:create_failed, reason}}
        end
    end
  end

  defp write_artifacts(destination, artifacts) do
    Enum.reduce_while(artifacts, :ok, fn artifact, :ok ->
      path = Path.join(destination, artifact.path)

      result =
        with :ok <- File.mkdir_p(Path.dirname(path)),
             do: File.write(path, artifact.source, [:binary, :exclusive])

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
          verify_hash(destination, path, expected)
        else
          {:halt, {:error, :invalid_generation_path}}
        end

      _, _ ->
        {:halt, {:error, :invalid_generation_manifest}}
    end)
  end

  defp verify_hash(destination, path, expected) do
    case File.read(Path.join(destination, path)) do
      {:ok, source} ->
        if digest(source) == expected,
          do: {:cont, :ok},
          else: {:halt, {:error, {:hash_mismatch, path}}}

      {:error, reason} ->
        {:halt, {:error, {:read_failed, path, reason}}}
    end
  end

  defp safe_path?(path),
    do: Path.type(path) == :relative and Enum.all?(Path.split(path), &(&1 not in [".", ".."]))

  defp manifest_identity(manifest) do
    keys =
      ~w(generation_id interface_sha256 plan_sha256 options_sha256 observations_sha256 selections_sha256)

    fields =
      ~w(schema compiler_id runtime_abi generation_id interface_sha256 plan_sha256 plan_encoding options_sha256 namespace environment observations_sha256 selections_sha256 files)

    if Enum.sort(Map.keys(manifest)) == Enum.sort(fields) and
         manifest["compiler_id"] == Compiler.semantic_id() and
         manifest["runtime_abi"] == Compiler.runtime_abi() and
         manifest["plan_encoding"] == Compiler.plan_encoding() and
         Compiler.module?(manifest["namespace"]) and
         manifest["generation_id"] == Compiler.generation_id_from_digest(manifest["plan_sha256"]) and
         Enum.all?(keys, fn key ->
           is_binary(manifest[key]) and Regex.match?(~r/^[0-9a-f]{64}$/, manifest[key])
         end), do: :ok, else: {:error, :invalid_generation_manifest}
  end

  defp manifest_files(files, namespace) do
    valid =
      valid_files?(files, namespace)

    if valid and length(Enum.uniq_by(files, & &1["path"])) == length(files) and
         length(Enum.uniq_by(files, & &1["module"])) == length(files),
       do: :ok,
       else: {:error, :invalid_generation_manifest}
  end

  defp valid_files?(files, namespace) do
    Enum.all?(files, fn
      %{"path" => path, "module" => module, "exports" => exports, "sha256" => hash} = file
      when is_binary(path) and is_binary(hash) and is_list(exports) ->
        map_size(file) == 4 and Compiler.module?(module) and
          in_namespace?(module, namespace) and
          safe_path?(path) and path == Compiler.output_path(module) and
          Regex.match?(~r/^[0-9a-f]{64}$/, hash) and
          Compiler.valid_exports?(exports)

      _ ->
        false
    end)
  end

  defp in_namespace?(module, namespace) do
    module == namespace or String.starts_with?(module, namespace <> ".")
  end

  defp publication_options(opts) do
    if Keyword.keyword?(opts) and Enum.uniq(Keyword.keys(opts)) == Keyword.keys(opts) and
         Enum.all?(
           Keyword.keys(opts),
           &(&1 in [:namespace, :reserved_modules, :missing_policy, :stub_only_policy])
         ) and
         Compiler.module?(opts[:namespace]) and Keyword.has_key?(opts, :reserved_modules) and
         is_list(opts[:reserved_modules]) and
         Enum.all?(opts[:reserved_modules], &Compiler.module?/1),
       do: :ok,
       else: {:error, :explicit_namespace_and_reserved_inventory_required}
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
        collect_paths(read_child(root, relative, name, depth), acc)
      end)
    else
      false -> {:error, :generation_tree_limit}
      {:error, reason} -> {:error, {:read_failed, relative, reason}}
    end
  end

  defp read_child(root, relative, name, depth) do
    child = if relative == "", do: name, else: Path.join(relative, name)

    case File.lstat(Path.join(root, child)) do
      {:ok, %{type: :regular}} -> {:ok, [child]}
      {:ok, %{type: :directory}} -> tree(root, child, depth + 1)
      {:ok, _} -> {:error, :generation_symlink_or_special_file}
      {:error, reason} -> {:error, {:read_failed, child, reason}}
    end
  end

  defp collect_paths(result, acc) do
    case result do
      {:ok, paths} when length(paths) + length(acc) <= 8192 -> {:cont, {:ok, paths ++ acc}}
      {:ok, _} -> {:halt, {:error, :generation_tree_limit}}
      {:error, _} = error -> {:halt, error}
    end
  end

  defp identity_options(opts, observations, selections) do
    identity = digest(:erlang.term_to_binary({observations, selections}, [:deterministic]))
    opts = Keyword.put(opts, :input_identity, identity)

    if is_binary(observations["library_origin"]),
      do: Keyword.put_new(opts, :library_origin, observations["library_origin"]),
      else: opts
  end

  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
