defmodule SnakeBridge.Launch do
  @moduledoc "Validate a prepared deployment before acquisition. No installation or generation."
  def artifact!(lang, path) do
    {:ok, _, _, digest} = local(lang, Path.expand(path))
    digest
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

  defp program("python", exe) do
    with {:ok, resolution} <- SnakeBridge.Env.guest(exe) do
      {:ok, resolution.executable, Map.new(resolution.environment)}
    end
  end

  defp program(_, _), do: :invalid

  def resolve(%{language: lang, executable: exe, artifact: expected, exports: file} = p)
      when map_size(p) == 5 and is_binary(exe) do
    with {:ok, program, env, ^expected} <- local(lang, exe) do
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
