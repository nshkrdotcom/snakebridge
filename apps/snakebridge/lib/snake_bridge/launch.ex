defmodule SnakeBridge.Launch do
  @moduledoc "Validate a prepared deployment before acquisition. No installation or generation."
  @doc "Read a prepared target by its trusted manifest pin. Mutable inputs are reverified on launch."
  def profile!(root, lang, digest) do
    pin = File.read!(Path.join(root, lang <> ".pin"))

    unless Regex.match?(~r/\A[0-9a-f]{64}\z/, pin),
      do: raise(ArgumentError, "invalid release pin")

    dir = Path.expand(pin, root)
    data = File.read!(Path.join(dir, "manifest.json"))
    unless hash(data) == pin, do: raise(ArgumentError, "manifest digest mismatch")
    manifest = JSON.decode!(data)

    unless manifest["language"] == lang and
             manifest["target"] == to_string(:erlang.system_info(:system_architecture)) and
             manifest["files"]["exports.json"] == digest,
           do: raise(ArgumentError, "deployment does not match language, target or exports")

    for {name, expected} <- manifest["files"] do
      unless hash(File.read!(Path.join(dir, name))) == expected,
        do: raise(ArgumentError, "release file digest mismatch")
    end

    %{
      language: lang,
      digest: digest,
      artifact: manifest["executable_sha256"],
      executable: manifest["launcher"],
      exports: Path.join(dir, "exports.json"),
      environment: manifest["environment"]
    }
  end

  def artifact!(lang, path) do
    case local(lang, Path.expand(path)) do
      {:ok, _, _, digest} -> digest
      _ -> raise ArgumentError, "invalid guest executable"
    end
  end

  defp local(lang, exe) do
    with true <- Path.type(exe) == :absolute and System.find_executable(exe) == exe,
         {:ok, program, env} <- program(lang, exe),
         {:ok, bin} <- File.read(program) do
      {:ok, program, env, hash(bin)}
    else
      _ -> :invalid
    end
  end

  defp program("rust", exe), do: {:ok, exe, %{}}

  defp program("python", launcher) do
    if match?({:win32, _}, :os.type()) do
      # Pass the same venv identity as the Windows launcher directly to the interpreter.
      config = Path.expand("../../pyvenv.cfg", launcher)

      with {:ok, text} <- File.read(config),
           [_, home] <- Regex.run(~r/^home = ([^\r\n]+)/m, text),
           :absolute <- Path.type(home) do
        {:ok, Path.join(home, "python.exe"), %{"__PYVENV_LAUNCHER__" => launcher}}
      else
        _ -> {:error, :invalid_environment_spec}
      end
    else
      {:ok, launcher, %{}}
    end
  end

  defp program(_, _), do: :invalid

  def resolve(
        %{language: lang, executable: exe, artifact: expected, exports: file, environment: files} =
          p
      )
      when map_size(p) == 6 and is_binary(exe) do
    with true <-
           is_map(files) and
             Enum.all?(files, fn {path, sha} ->
               case File.read(path) do
                 {:ok, bytes} -> hash(bytes) == sha
                 _ -> false
               end
             end),
         {:ok, program, env, ^expected} <- local(lang, exe) do
      prepare(p, program, env, file)
    else
      _ -> :invalid
    end
  end

  def resolve(_), do: :invalid

  # The agent authenticates its own executable and argv against the pinned profile.
  def remote(%{agent_exports: path} = p) when map_size(p) == 5 and is_binary(path),
    do: prepare(p, nil, %{}, path)

  def remote(_), do: :invalid

  defp prepare(
         %{language: lang, exports: file, digest: digest, artifact: expected},
         exe,
         env,
         guest_file
       )
       when lang in ["rust", "python"] and is_binary(file) and is_binary(expected) do
    with true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, expected) and Path.type(file) == :absolute,
         {:ok, %{size: n, type: :regular}} when n in 1..1_048_576 <- File.stat(file),
         {:ok, bytes} <- File.read(file),
         ^digest <- hash(bytes),
         {:ok, entries} when is_list(entries) and entries != [] <- JSON.decode(bytes),
         true <-
           Enum.all?(entries, fn
             %{
               "language" => ^lang,
               "name" => name,
               "binding_id" => id,
               "ref" => %{"interface_id" => _, "operation_id" => _}
             }
             when is_binary(name) and is_binary(id) ->
               true

             _ ->
               false
           end) do
      deployment = hash([lang, 0, digest, expected])

      argv =
        case lang do
          "python" -> ["-I", "-m", "snakebridge_guest.linked", guest_file, deployment]
          "rust" -> [deployment]
        end

      {:ok, entries, exe, env, argv, deployment}
    else
      _ -> :invalid
    end
  end

  defp prepare(_, _, _, _), do: :invalid
  defp hash(value), do: Base.encode16(:crypto.hash(:sha256, value), case: :lower)
end
