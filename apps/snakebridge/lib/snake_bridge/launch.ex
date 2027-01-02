defmodule SnakeBridge.Launch do
  @moduledoc "Verify pinned release evidence and an explicit installation before acquisition."
  alias Snakepit.Core.Error
  @metadata_limit 1_048_576
  @source_limit 16_777_216
  @packages ~w(snakebridge_guest snakepit_guest)
  # Skip site initialization, .pth execution and user paths. Only the verified
  # relative site directory is added to the interpreter's isolated search path.
  @bootstrap """
  import os, runpy, sys
  root = os.path.dirname(os.path.dirname(sys.executable))
  sys.path.append(os.path.join(root, sys.argv.pop(1)))
  runpy.run_module("snakebridge_guest.launch", run_name="__main__")
  """
  @profile_keys [:binding, :digest, :exports, :language, :manifest, :manifest_sha256]

  @doc "Select a verified local deployment. Supply an approved pin to constrain the local selector."
  def profile(root, language, release, approved_pin \\ nil) do
    with true <-
           is_binary(root) and String.valid?(root) and language in ["python", "rust"] and
             sha?(release),
         root = Path.expand(root),
         {:ok, pin} <- read(Path.join(root, language <> ".pin"), 64, "pin"),
         true <- sha?(pin) and (is_nil(approved_pin) or approved_pin == pin),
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
         {:ok, entries} <- profile_exports(manifest, profile),
         {:ok, program, env, guest_manifest, guest_transport} <- installation(manifest, profile) do
      argv =
        if profile.language == "python",
          do: [
            "-I",
            "-B",
            "-S",
            "-c",
            @bootstrap,
            manifest["environment"]["site"],
            guest_manifest,
            profile.manifest_sha256,
            guest_transport
          ],
          else: [guest_manifest, profile.manifest_sha256, guest_transport]

      {:ok,
       %{
         entries: entries,
         executable: program,
         env: env,
         argv: argv,
         deployment: profile.manifest_sha256,
         release: profile.digest,
         language: profile.language,
         handler: manifest["handler"],
         binding_abi: manifest["contracts"]["binding_abi"],
         access_profile: hd(manifest["handler"]["allowed_access_profiles"])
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
      {:local, path} ->
        absolute?(path)

      {:remote, %{manifest: manifest, transport: transport} = paths} ->
        map_size(paths) == 2 and target_absolute?(manifest) and target_absolute?(transport)

      _ ->
        false
    end
  end

  defp manifest_shape(m, p) when is_map(m) do
    valid =
      Enum.sort(Map.keys(m)) ==
        ~w(contracts environment executable_sha256 files handler language provenance schema target) and
        m["schema"] === 3 and m["language"] == p.language and identifier?(m["target"], 256) and
        sha?(m["executable_sha256"]) and contracts?(m["contracts"]) and
        provenance?(m["provenance"]) and
        policy?(m["language"], m["contracts"]["binding_abi"], m["handler"]) and
        manifest_files?(m, p) and environment_shape(m["environment"], p.language) and
        application_profile?(m)

    if valid, do: :ok, else: error(:invalid_manifest)
  end

  defp manifest_shape(_, _), do: error(:invalid_manifest)

  defp application_profile?(%{
         "handler" => %{"allowed_access_profiles" => ["constrained_service"]},
         "environment" => %{"files" => files}
       }),
       do: sha?(files["snakebridge_application.py"])

  defp application_profile?(_), do: true

  defp contracts?(c) when is_map(c),
    do:
      Enum.sort(Map.keys(c)) == ~w(binding_abi guest_message handler_abi value_encoding) and
        c["guest_message"] === 4 and c["value_encoding"] == "pg3/1" and
        c["handler_abi"] == "snakepit.handler/2" and
        c["binding_abi"] in ~w(snakebridge.owned/3 snakebridge.python/2)

  defp contracts?(_), do: false

  defp provenance?(p) when is_map(p),
    do:
      Enum.sort(Map.keys(p)) ==
        ~w(bridge_guest_sdk_version compiler_id pit_guest_sdk_version plan_id plan_schema) and
        sha?(p["plan_id"]) and p["plan_schema"] == "snakebridge.surface/3" and
        p["compiler_id"] == "snakebridge.compiler/5" and
        p["pit_guest_sdk_version"] == "0.15.0" and p["bridge_guest_sdk_version"] == "0.19.0"

  defp provenance?(_), do: false

  @limits %{
    "frame_bytes" => 8_388_608,
    "wire_nodes" => 131_072,
    "wire_depth" => 112,
    "metadata_field_bytes" => 1_048_576,
    "metadata_total_bytes" => 2_097_152,
    "value_nodes" => 10_000,
    "value_bytes" => 1_048_576,
    "value_depth" => 32,
    "argument_slots" => 64,
    "payload_handles" => 64,
    "live_handles" => 32,
    "scopes" => 1,
    "release_batch_handles" => 32
  }
  defp policy?(language, abi, h) when is_map(h) do
    with true <-
           Enum.sort(Map.keys(h)) ==
             ~w(allowed_access_profiles capabilities configured_hard_ms session_principal_policy_ref supported_limits),
         [profile] <- h["allowed_access_profiles"],
         true <-
           (abi == "snakebridge.owned/3" and profile == "contract_bound") or
             (language == "python" and abi == "snakebridge.python/2" and
                profile in ~w(contract_bound constrained_service trusted_dynamic)),
         %{"copied" => true, "serial" => true, "scoped_buffer" => resources} = caps <-
           h["capabilities"],
         true <-
           map_size(caps) == 3 and is_boolean(resources) and
             (profile != "constrained_service" or not resources),
         hard when is_integer(hard) and hard > 0 and hard <= 86_400_000 <- h["configured_hard_ms"],
         true <- identifier?(h["session_principal_policy_ref"], 256),
         limits when is_map(limits) <- h["supported_limits"],
         max =
           if(abi == "snakebridge.python/2",
             do: Map.merge(@limits, %{"live_handles" => 1024, "scopes" => 4096}),
             else: @limits
           ),
         true <- Enum.sort(Map.keys(limits)) == Enum.sort(Map.keys(max)) do
      Enum.all?(max, fn {key, cap} ->
        if key in ~w(live_handles scopes payload_handles) and not resources,
          do: limits[key] === 0,
          else: is_integer(limits[key]) and limits[key] in 1..cap
      end)
    else
      _ -> false
    end
  end

  defp policy?(_, _, _), do: false

  defp manifest_files?(m, p) do
    generated = m["handler"]["allowed_access_profiles"] == ["contract_bound"]

    is_map(m["files"]) and
      Enum.sort(Map.keys(m["files"])) == if(generated, do: ~w(exports.json wrapper.ex), else: []) and
      Enum.all?(Map.values(m["files"]), &sha?/1) and
      if generated,
        do: m["files"]["exports.json"] == p.digest,
        else:
          sha256(["snakebridge.runtime-release/1", <<0>>, m["provenance"]["plan_id"]]) == p.digest
  end

  defp profile_exports(m, p) do
    if m["files"] == %{} do
      {:ok, []}
    else
      with {:ok, exports} <- read(p.exports, @metadata_limit, "exports"),
           :ok <- matches(exports, p.digest, "exports"),
           {:ok, entries} <- json(exports, :invalid_exports),
           :ok <- profile_table(entries, p.language, m["contracts"]["binding_abi"]) do
        {:ok, entries}
      end
    end
  end

  defp profile_table(entries, language, "snakebridge.owned/3"),
    do: export_table(entries, language)

  defp profile_table(
         %{
           "schema" => "snakebridge.python.exports/2",
           "generation_id" => id,
           "exports" => entries
         } = table,
         "python",
         "snakebridge.python/2"
       ) do
    if map_size(table) == 3 and identifier?(id, 256) and is_list(entries) and
         length(entries) in 1..4096 and
         Enum.all?(entries, &reflection_entry?/1) and
         length(Enum.uniq_by(entries, &{&1["operation_id"], &1["interface_id"]})) ==
           length(entries), do: :ok, else: error(:invalid_exports)
  end

  defp profile_table(_, _, _), do: error(:invalid_exports)

  defp reflection_entry?(e) when is_map(e) do
    Enum.sort(Map.keys(e)) ==
      ~w(binding_id interface_id kind module name operation_id path receiver) and
      Enum.all?(~w(binding_id interface_id operation_id), &sha?(e[&1])) and
      identifier?(e["name"], 120) and is_boolean(e["receiver"]) and
      e["kind"] in ~w(call construct class_method static_method get method attr set_attr) and
      if(e["receiver"],
        do: is_nil(e["module"]) or identifier?(e["module"], 1024),
        else: identifier?(e["module"], 1024)
      ) and
      is_list(e["path"]) and length(e["path"]) in 1..32 and
      Enum.all?(e["path"], &identifier?(&1, 1024))
  end

  defp reflection_entry?(_), do: false
  defp sha256(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  defp environment_shape(environment, "rust"), do: environment == %{}

  defp environment_shape(%{"site" => site, "files" => files} = env, "python")
       when is_map(files) do
    map_size(env) == 2 and site_entry?(site) and Path.basename(site) == "site-packages" and
      map_size(files) in 2..4096 and
      Enum.all?(@packages, &Map.has_key?(files, &1 <> "/__init__.py")) and
      Enum.all?(files, fn {path, hash} -> site_entry?(path) and sha?(hash) end)
  end

  defp environment_shape(_, _), do: false

  defp site_entry?(path) when is_binary(path) do
    parts = String.split(path, "/")

    identifier?(path, 512) and not String.contains?(path, ["\\", ":"]) and length(parts) in 1..32 and
      Enum.all?(parts, &(&1 not in ["", ".", ".."]))
  end

  defp site_entry?(_), do: false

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

  defp installation(_manifest, %{binding: {:remote, %{manifest: path, transport: transport}}}),
    do: {:ok, nil, %{}, path, transport}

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
      {:ok, program, env, profile.manifest, binding["guest_transport"]}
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
      Enum.sort(Map.keys(binding)) == ~w(guest_transport launcher manifest_sha256 pyvenv_cfg) and
        absolute?(binding["guest_transport"]) and
        binding["manifest_sha256"] == profile.manifest_sha256 and absolute?(binding["launcher"]) and
        if profile.language == "rust" do
          is_nil(binding["pyvenv_cfg"])
        else
          venv_config?(binding["pyvenv_cfg"], binding)
        end

    if valid, do: :ok, else: error(:invalid_environment)
  end

  defp binding_shape(_, _), do: error(:invalid_environment)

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
         site = Path.join(Path.dirname(cfg["path"]), manifest["environment"]["site"]),
         {:ok, {inventory, _, _}} <- walk(site, "", {%{}, 0, 0}, 0),
         true <- inventory == manifest["environment"]["files"] do
      :ok
    else
      false -> error(:artifact_mismatch, "environment")
      {:error, _} = error -> error
    end
  end

  defp walk(path, logical, {files, count, total}, depth) when depth <= 32 and count <= 16_384 do
    state = {files, count + 1, total}

    case File.lstat(path) do
      {:ok, %{type: :directory}} ->
        with {:ok, names} <- File.ls(path), true <- length(names) <= 4096 do
          walk_directory(names, path, state, logical, depth)
        else
          _ -> error(:invalid_environment, "inventory")
        end

      {:ok, %{type: :regular, size: size}} when total + size <= 1_073_741_824 ->
        walk_file(path, logical, {files, count + 1, total + size})

      _ ->
        error(:invalid_environment, "inventory")
    end
  end

  defp walk(_, _, _, _), do: error(:invalid_environment, "inventory")

  defp walk_directory(names, path, state, logical, depth) do
    Enum.reduce_while(Enum.sort(names), {:ok, state}, fn name, {:ok, found} ->
      child = if logical == "", do: name, else: logical <> "/" <> name

      case walk(Path.join(path, name), child, found, depth + 1) do
        {:ok, _} = next -> {:cont, next}
        error -> {:halt, error}
      end
    end)
  end

  defp walk_file(path, logical, {files, count, total}) do
    with true <- site_entry?(logical) and map_size(files) < 4096,
         {:ok, hash} <- fingerprint(path, 268_435_456, "environment") do
      {:ok, {Map.put(files, logical, hash), count, total}}
    else
      false -> error(:invalid_environment, "inventory")
      error -> error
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

  defp export_table(entries, language) when is_list(entries) and length(entries) in 1..4096 do
    valid = Enum.all?(entries, &export?(&1, language))
    names = for entry <- entries, is_map(entry), do: entry["name"]
    pairs = for entry <- entries, is_map(entry), do: entry["ref"]

    if valid and names == Enum.sort(names) and length(Enum.uniq(names)) == length(entries) and
         length(Enum.uniq(pairs)) == length(entries), do: :ok, else: error(:invalid_exports)
  end

  defp export_table(_, _), do: error(:invalid_exports)

  @optional_export_keys ~w(sources call_kind receiver_type finalizer read_limit)
  defp export?(row, language) when is_map(row) do
    sources = Map.get(row, "sources", %{})

    (language == "python" or not Map.has_key?(row, "sources")) and is_map(sources) and
      Enum.all?(sources, fn {k, v} ->
        identifier?(k, 256) and Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_.]*\z/, k) and sha?(v)
      end) and
      valid_optional_fields?(row, language) and
      Enum.sort(Map.keys(Map.drop(row, @optional_export_keys))) ==
        ~w(binding_id language library name output parameters ref source_sha256 symbol) and
      row["language"] == language and export_name?(row["name"]) and
      library?(language, row["library"]) and callable?(language, row["symbol"]) and
      SnakeBridge.Linked.supported?(row) and
      sha?(row["source_sha256"]) and sha?(row["binding_id"]) and
      export_ref?(row)
  end

  defp export?(_, _), do: false

  defp valid_optional_fields?(row, language) do
    receiver_ok =
      case Map.fetch(row, "receiver_type") do
        :error ->
          true

        {:ok, r} ->
          language == "python" and is_binary(r) and
            Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_.]*\z/, r) and byte_size(r) <= 256
      end

    finalizer_ok =
      case Map.fetch(row, "finalizer") do
        :error ->
          true

        {:ok, f} ->
          language == "python" and is_binary(f) and
            Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, f)
      end

    receiver_ok and finalizer_ok and
      (not Map.has_key?(row, "read_limit") or
         (language == "python" and row["read_limit"] in 1..1_048_576 and row["output"] == "bytes"))
  end

  defp export_ref?(row) do
    is_map(row["ref"]) and Enum.sort(Map.keys(row["ref"])) == ~w(interface_hash operation_id) and
      Enum.all?(Map.values(row["ref"]), &sha?/1)
  end

  defp export_name?(name),
    do: identifier?(name, 120) and Regex.match?(~r/\A[a-z][a-z0-9_]*[!?]?\z/, name)

  defp callable?("python", name),
    do:
      identifier?(name, 256) and
        Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*\z/, name)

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

  defp absolute?(value),
    do:
      identifier?(value, 4096) and Path.type(value) == :absolute and
        Enum.all?(Path.split(value), &(&1 not in [".", ".."]))

  # The controller's path parser cannot classify the other supported target OS.
  defp target_absolute?(value),
    do:
      identifier?(value, 4096) and
        (String.starts_with?(value, "/") or Regex.match?(~r/\A[A-Za-z]:[\\\/]/, value) or
           Regex.match?(~r/\A\\\\[^\\\/]+[\\\/][^\\\/]+(?:[\\\/]|$)/, value))

  defp plain_parents(path) do
    parent = Path.dirname(path)

    case File.lstat(parent) do
      {:ok, %{type: :directory}} when parent == path -> :ok
      {:ok, %{type: :directory}} -> plain_parents(parent)
      _ -> {:error, :invalid_path}
    end
  end

  defp read(path, limit, role) do
    with :ok <- plain_parents(path),
         {:ok, %{type: :regular, size: size}} when size >= 1 and size <= limit <- File.lstat(path),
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
         {:ok, file} <- File.open(path, [:read, :binary, :raw]) do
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
    case :file.read(file, 65_536) do
      :eof ->
        {:ok, Base.encode16(:crypto.hash_final(context), case: :lower)}

      {:ok, bytes} when is_binary(bytes) ->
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
