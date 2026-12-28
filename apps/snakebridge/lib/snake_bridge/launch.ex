defmodule SnakeBridge.Launch do
  @moduledoc "Verify pinned release evidence and an explicit installation before acquisition."
  alias Snakepit.Core.Error
  @metadata_limit 1_048_576
  @source_limit 16_777_216
  @packages ~w(snakebridge_guest snakepit_guest)
  @profile_keys [:binding, :digest, :exports, :language, :manifest, :manifest_sha256]

  @doc "Select a prepared local deployment. Runtime never installs or discovers packages."
  def profile(root, language, release) do
    with true <-
           is_binary(root) and String.valid?(root) and language in ["python", "rust"] and
             sha?(release),
         root = Path.expand(root),
         {:ok, pin} <- read(Path.join(root, language <> ".pin"), 64, "pin"),
         true <- sha?(pin),
         directory = Path.join(root, pin),
         value = %{
           language: language,
           digest: release,
           manifest: Path.join(directory, "manifest.json"),
           manifest_sha256: pin,
           exports: Path.join(directory, "exports.json"),
           binding: {:local, Path.join([root, "bindings", pin <> ".json"])}
         },
         {:ok, _} <- resolve(value) do
      {:ok, value}
    else
      {:error, _} = error -> error
      _ -> error(:invalid_profile, "pin")
    end
  end

  @doc "Return the actual executable digest during explicit build preparation."
  def artifact(language, launcher) when language in ["python", "rust"] do
    with true <- absolute?(launcher),
         {:ok, program, _env} <- program(language, launcher),
         :ok <- executable(program),
         {:ok, digest} <- fingerprint(program, :infinity, "executable") do
      {:ok, digest}
    else
      {:error, _} = error -> error
      _ -> error(:invalid_environment, "executable")
    end
  end

  def artifact(_, _), do: error(:invalid_profile, "language")

  def artifact!(language, launcher) do
    case artifact(language, Path.expand(launcher)) do
      {:ok, digest} -> digest
      {:error, %Error{code: code}} -> raise ArgumentError, "invalid prepared executable: #{code}"
    end
  end

  @doc "Validate portable evidence and local or authenticated remote launch inputs."
  def resolve(profile) do
    with :ok <- profile_shape(profile),
         {:ok, bytes} <- read(profile.manifest, @metadata_limit, "manifest"),
         :ok <- matches(bytes, profile.manifest_sha256, "manifest"),
         {:ok, manifest} <- json(bytes, :invalid_manifest),
         :ok <- manifest_shape(manifest, profile),
         :ok <- release_files(manifest, profile),
         {:ok, exports} <- read(profile.exports, @metadata_limit, "exports"),
         :ok <- matches(exports, profile.digest, "exports"),
         {:ok, entries} <- json(exports, :invalid_exports),
         :ok <- export_table(entries, profile.language),
         {:ok, program, env, guest_exports} <- installation(manifest, profile) do
      argv =
        if profile.language == "python",
          do: ["-I", "-m", "snakebridge_guest.linked", guest_exports, profile.manifest_sha256],
          else: [profile.manifest_sha256]

      {:ok,
       %{
         entries: entries,
         executable: program,
         env: env,
         argv: argv,
         deployment: profile.manifest_sha256,
         release: profile.digest,
         language: profile.language
       }}
    end
  end

  defp profile_shape(p) when is_map(p) do
    valid =
      Enum.sort(Map.keys(p)) == @profile_keys and p.language in ["python", "rust"] and
        sha?(p.digest) and sha?(p.manifest_sha256) and absolute?(p.manifest) and
        absolute?(p.exports) and
        binding_path?(p)

    if valid, do: :ok, else: error(:invalid_profile)
  end

  defp profile_shape(_), do: error(:invalid_profile)

  defp binding_path?(p) do
    case p.binding do
      {:local, path} -> absolute?(path)
      {:remote, path} -> target_absolute?(path)
      _ -> false
    end
  end

  defp manifest_shape(m, p) when is_map(m) do
    valid =
      Enum.sort(Map.keys(m)) == ~w(environment executable_sha256 files language schema target) and
        m["schema"] === 1 and m["language"] == p.language and identifier?(m["target"], 256) and
        sha?(m["executable_sha256"]) and manifest_files?(m, p) and
        environment_shape(m["environment"], p.language)

    if valid, do: :ok, else: error(:invalid_manifest)
  end

  defp manifest_shape(_, _), do: error(:invalid_manifest)

  defp manifest_files?(m, p) do
    is_map(m["files"]) and
      Enum.sort(Map.keys(m["files"])) == ~w(exports.json wrapper.ex) and
      Enum.all?(Map.values(m["files"]), &sha?/1) and m["files"]["exports.json"] == p.digest
  end

  defp environment_shape(environment, "rust"), do: environment == %{}

  defp environment_shape(environment, "python") when is_map(environment) do
    map_size(environment) in 2..4096 and
      Enum.all?(@packages, &Map.has_key?(environment, &1 <> "/__init__.py")) and
      Enum.all?(environment, fn {path, hash} -> logical_source?(path) and sha?(hash) end)
  end

  defp environment_shape(_, _), do: false

  defp logical_source?(path) when is_binary(path) do
    parts = String.split(path, "/")

    identifier?(path, 512) and not String.contains?(path, "\\") and length(parts) in 2..32 and
      hd(parts) in @packages and Enum.all?(parts, &(&1 not in ["", ".", ".."])) and
      String.ends_with?(path, ".py")
  end

  defp logical_source?(_), do: false

  defp release_files(manifest, profile) do
    Enum.reduce_while(manifest["files"], :ok, fn {name, expected}, :ok ->
      result =
        with {:ok, actual} <-
               fingerprint(Path.join(Path.dirname(profile.manifest), name), @source_limit, name),
             do: compare(actual, expected, name)

      case result do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp installation(_manifest, %{binding: {:remote, path}}), do: {:ok, nil, %{}, path}

  defp installation(manifest, %{binding: {:local, path}} = profile) do
    with :ok <- target(manifest["target"]),
         {:ok, bytes} <- read(path, @metadata_limit, "binding"),
         {:ok, binding} <- json(bytes, :invalid_environment),
         :ok <- binding_shape(binding, profile),
         :ok <- environment(binding, manifest, profile.language),
         {:ok, program, env} <- program(profile.language, binding["launcher"]),
         :ok <- executable(program),
         {:ok, actual} <- fingerprint(program, :infinity, "executable"),
         :ok <- compare(actual, manifest["executable_sha256"], "executable") do
      {:ok, program, env, profile.exports}
    else
      {:error, _} = error -> error
    end
  end

  defp target(value),
    do:
      if(value == to_string(:erlang.system_info(:system_architecture)),
        do: :ok,
        else: error(:unsupported_target)
      )

  defp executable(path),
    do:
      if(same_path?(System.find_executable(path), path),
        do: :ok,
        else: error(:invalid_environment, "executable")
      )

  defp binding_shape(binding, profile) when is_map(binding) do
    valid =
      Enum.sort(Map.keys(binding)) == ~w(environment_roots launcher manifest_sha256 pyvenv_cfg) and
        binding["manifest_sha256"] == profile.manifest_sha256 and absolute?(binding["launcher"]) and
        is_map(binding["environment_roots"]) and
        if profile.language == "rust" do
          binding["environment_roots"] == %{} and is_nil(binding["pyvenv_cfg"])
        else
          python_roots?(binding)
        end

    if valid, do: :ok, else: error(:invalid_environment)
  end

  defp binding_shape(_, _), do: error(:invalid_environment)

  defp python_roots?(binding) do
    roots = binding["environment_roots"]
    cfg = binding["pyvenv_cfg"]

    Enum.sort(Map.keys(roots)) == @packages and Enum.all?(Map.values(roots), &absolute?/1) and
      venv_config?(cfg, binding) and
      Enum.all?(roots, fn {package, root} ->
        Path.basename(root) == package and inside?(root, Path.dirname(cfg["path"]))
      end)
  end

  defp venv_config?(cfg, binding) do
    is_map(cfg) and Enum.sort(Map.keys(cfg)) == ~w(path sha256) and
      absolute?(cfg["path"]) and sha?(cfg["sha256"]) and
      same_path?(cfg["path"], config_path(binding["launcher"]))
  end

  defp environment(_binding, _manifest, "rust"), do: :ok

  defp environment(binding, manifest, "python") do
    cfg = binding["pyvenv_cfg"]

    with {:ok, bytes} <- read(cfg["path"], 65_536, "pyvenv_cfg"),
         :ok <- matches(bytes, cfg["sha256"], "pyvenv_cfg"),
         {:ok, _home} <- venv_home(bytes),
         {:ok, inventory} <- inventory(binding["environment_roots"]),
         true <- inventory == manifest["environment"] do
      :ok
    else
      false -> error(:artifact_mismatch, "environment")
      {:error, _} = error -> error
    end
  end

  defp inventory(roots) do
    result =
      Enum.reduce_while(roots, {:ok, {%{}, 0}}, fn {package, root}, {:ok, state} ->
        case walk(root, package, state, 0) do
          {:ok, _} = next -> {:cont, next}
          error -> {:halt, error}
        end
      end)

    case result do
      {:ok, {files, _count}} -> {:ok, files}
      error -> error
    end
  end

  defp walk(path, logical, {files, count}, depth) when depth <= 32 and count < 16_384 do
    state = {files, count + 1}

    case File.lstat(path) do
      {:ok, %{type: :directory}} ->
        with {:ok, names} <- File.ls(path), true <- length(names) <= 4096 do
          walk_directory(names, path, state, logical, depth)
        else
          _ -> error(:invalid_environment, "inventory")
        end

      {:ok, %{type: :regular}} ->
        walk_file(path, logical, state)

      _ ->
        error(:invalid_environment, "inventory")
    end
  end

  defp walk(_, _, _, _), do: error(:invalid_environment, "inventory")

  defp walk_directory(names, path, state, logical, depth) do
    Enum.reduce_while(Enum.sort(names), {:ok, state}, fn name, {:ok, found} ->
      case walk(Path.join(path, name), logical <> "/" <> name, found, depth + 1) do
        {:ok, _} = next -> {:cont, next}
        error -> {:halt, error}
      end
    end)
  end

  defp walk_file(path, logical, {files, count} = state) do
    if String.ends_with?(logical, ".py") do
      with true <- logical_source?(logical) and map_size(files) < 4096,
           {:ok, hash} <- fingerprint(path, @source_limit, "environment") do
        {:ok, {Map.put(files, logical, hash), count + 1}}
      else
        false -> error(:invalid_environment, "inventory")
        {:error, _} = error -> error
      end
    else
      {:ok, state}
    end
  end

  defp program("rust", executable), do: {:ok, executable, %{}}

  defp program("python", launcher) do
    with {:ok, cfg} <- read(config_path(launcher), 65_536, "pyvenv_cfg"),
         {:ok, home} <- venv_home(cfg) do
      if match?({:win32, _}, :os.type()),
        do: {:ok, Path.join(home, "python.exe"), %{"__PYVENV_LAUNCHER__" => launcher}},
        else: {:ok, launcher, %{}}
    end
  end

  @doc "Parse one absolute pyvenv home assignment, allowing normal whitespace and CRLF."
  def venv_home(text) when is_binary(text) and byte_size(text) <= 65_536 do
    if String.valid?(text) do
      values = Regex.scan(~r/^[\t ]*home[\t ]*=[\t ]*([^\r\n]*)/m, text, capture: :all_but_first)

      resolve_home(values)
    else
      error(:invalid_environment, "pyvenv_cfg")
    end
  end

  def venv_home(_), do: error(:invalid_environment, "pyvenv_cfg")

  defp resolve_home(values) do
    case values do
      [[value]] ->
        home = String.trim(value)
        if absolute?(home), do: {:ok, home}, else: error(:invalid_environment, "pyvenv_cfg")

      _ ->
        error(:invalid_environment, "pyvenv_cfg")
    end
  end

  defp same_path?(left, right) when is_binary(left) and is_binary(right) do
    Enum.all?(Path.split(left), &(&1 not in [".", ".."])) and
      Enum.all?(Path.split(right), &(&1 not in [".", ".."])) and
      Path.expand(left) == Path.expand(right)
  end

  defp same_path?(_, _), do: false

  defp config_path(launcher), do: Path.join(Path.dirname(Path.dirname(launcher)), "pyvenv.cfg")

  defp inside?(path, root) do
    parts = Path.split(Path.expand(path))
    parent = Path.split(Path.expand(root))

    length(parts) > length(parent) and Enum.take(parts, length(parent)) == parent and
      Enum.all?(Path.split(path), &(&1 not in [".", ".."]))
  end

  defp export_table(entries, language) when is_list(entries) and length(entries) in 1..4096 do
    valid = Enum.all?(entries, &export?(&1, language))
    names = for entry <- entries, is_map(entry), do: entry["name"]
    pairs = for entry <- entries, is_map(entry), do: entry["ref"]

    if valid and names == Enum.sort(names) and length(Enum.uniq(names)) == length(entries) and
         length(Enum.uniq(pairs)) == length(entries), do: :ok, else: error(:invalid_exports)
  end

  defp export_table(_, _), do: error(:invalid_exports)

  defp export?(row, language) when is_map(row) do
    sources = Map.get(row, "sources", %{})

    (language == "python" or not Map.has_key?(row, "sources")) and is_map(sources) and
      Enum.all?(sources, fn {k, v} ->
        identifier?(k, 256) and Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_.]*\z/, k) and sha?(v)
      end) and
      valid_members?(row) and
      Enum.sort(Map.keys(Map.drop(row, ["sources", "members"]))) ==
        ~w(binding_id keywords language library name output parameters ref source_sha256 symbol) and
      row["language"] == language and export_name?(row["name"]) and
      library?(language, row["library"]) and callable?(language, row["symbol"]) and
      SnakeBridge.Linked.supported?(row) and
      sha?(row["source_sha256"]) and sha?(row["binding_id"]) and
      export_ref?(row)
  end

  defp export?(_, _), do: false

  defp valid_members?(%{"language" => "python", "parameters" => [%{"type" => type} | _]} = row)
       when type in ["raster", "bmp"] do
    members = row["members"]

    is_map(members) and
      Enum.sort(Map.keys(members)) ==
        ~w(close crop decode encode encoding formats metadata mode receiver size) and
      Enum.all?(
        Map.values(members),
        &(is_binary(&1) and Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]{0,63}\z/, &1))
      )
  end

  defp valid_members?(row), do: not Map.has_key?(row, "members")

  defp export_ref?(row) do
    is_map(row["ref"]) and Enum.sort(Map.keys(row["ref"])) == ~w(interface_id operation_id) and
      Enum.all?(Map.values(row["ref"]), &sha?/1)
  end

  defp export_name?(name),
    do: identifier?(name, 120) and Regex.match?(~r/\A[a-z][a-z0-9_]*[!?]?\z/, name)

  defp callable?("python", name),
    do: identifier?(name, 256) and Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]*\z/, name)

  defp callable?("rust", name),
    do:
      identifier?(name, 256) and
        Regex.match?(~r/\A(?:[A-Za-z][A-Za-z0-9_]*::)*[a-z][a-z0-9_]*\z/, name)

  defp library?("rust", name), do: symbol?(name)

  defp library?("python", name),
    do:
      identifier?(name, 256) and
        Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\z/, name)

  defp symbol?(name), do: identifier?(name, 256) and Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, name)

  defp sha?(value),
    do: is_binary(value) and byte_size(value) == 64 and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp identifier?(value, max),
    do:
      is_binary(value) and byte_size(value) in 1..max and String.valid?(value) and
        not String.contains?(value, <<0>>)

  defp absolute?(value), do: identifier?(value, 4096) and Path.type(value) == :absolute
  # The controller's path parser cannot classify the other supported target OS.
  defp target_absolute?(value),
    do:
      identifier?(value, 4096) and
        (String.starts_with?(value, "/") or Regex.match?(~r/\A[A-Za-z]:[\\\/]/, value) or
           Regex.match?(~r/\A\\\\[^\\\/]+[\\\/][^\\\/]+(?:[\\\/]|$)/, value))

  defp read(path, limit, role) do
    with {:ok, %{type: :regular, size: size}} when size >= 1 and size <= limit <- File.stat(path),
         {:ok, file} <- File.open(path, [:read, :binary]) do
      try do
        case IO.binread(file, limit + 1) do
          bytes when is_binary(bytes) and byte_size(bytes) == size -> {:ok, bytes}
          _ -> error(input_code(role), role)
        end
      after
        File.close(file)
      end
    else
      {:error, :enoent} -> error(:artifact_missing, role)
      {:error, :enotdir} -> error(:artifact_missing, role)
      _ -> error(input_code(role), role)
    end
  end

  defp fingerprint(path, limit, role) do
    with {:ok, %{type: :regular}} <- File.stat(path),
         {:ok, file} <- File.open(path, [:read, :binary]) do
      try do
        hash_stream(file, :crypto.hash_init(:sha256), 0, limit, role)
      after
        File.close(file)
      end
    else
      {:error, :enoent} -> error(:artifact_missing, role)
      _ -> error(:invalid_environment, role)
    end
  end

  defp hash_stream(file, context, count, limit, role) do
    case IO.binread(file, 65_536) do
      :eof ->
        {:ok, Base.encode16(:crypto.hash_final(context), case: :lower)}

      bytes when is_binary(bytes) ->
        if limit == :infinity or count + byte_size(bytes) <= limit,
          do:
            hash_stream(
              file,
              :crypto.hash_update(context, bytes),
              count + byte_size(bytes),
              limit,
              role
            ),
          else: error(input_code(role), role)

      _ ->
        error(:invalid_environment, role)
    end
  end

  defp json(bytes, code) do
    {value, _, ""} =
      :json.decode(bytes, nil, %{
        null: nil,
        object_start: fn _ -> %{} end,
        object_push: fn key, value, map ->
          false = Map.has_key?(map, key)
          Map.put(map, key, value)
        end,
        object_finish: fn map, acc -> {map, acc} end
      })

    {:ok, value}
  rescue
    _ -> error(code)
  end

  defp input_code(role) when role in ["binding", "pyvenv_cfg", "environment"],
    do: :invalid_environment

  defp input_code("exports"), do: :invalid_exports
  defp input_code("pin"), do: :invalid_profile
  defp input_code(_), do: :invalid_manifest

  defp matches(bytes, expected, role),
    do: compare(Base.encode16(:crypto.hash(:sha256, bytes), case: :lower), expected, role)

  defp compare(hash, hash, _), do: :ok
  defp compare(_, _, role), do: error(:artifact_mismatch, role)

  defp error(code, role \\ nil),
    do: {:error, Error.new(code, "", if(role, do: %{"role" => role}, else: %{}))}
end
