defmodule SnakeBridge.Launch do
  @moduledoc "Validate a prepared local deployment before acquisition. No installation or generation."
  def resolve(
        %{language: lang, executable: exe, exports: file, digest: digest, artifact: expected} = p
      )
      when map_size(p) == 5 and lang in ["rust", "python"] and is_binary(exe) and is_binary(file) do
    with true <- Path.type(exe) == :absolute and Path.type(file) == :absolute,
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
           end),
         true <- System.find_executable(exe) == exe,
         {:ok, bin} <- File.read(exe),
         ^expected <- hash(bin) do
      deployment = hash([lang, 0, digest, expected])

      case lang do
        "python" ->
          with {:ok, resolution} <- SnakeBridge.Env.existing(exe, []) do
            {:ok, entries, resolution.executable,
             ["-I", "-m", "snakebridge_guest.linked", file, deployment], deployment}
          end

        "rust" ->
          {:ok, entries, exe, [deployment], deployment}
      end
    else
      _ -> :invalid
    end
  end

  def resolve(_), do: :invalid
  defp hash(value), do: Base.encode16(:crypto.hash(:sha256, value), case: :lower)
end
