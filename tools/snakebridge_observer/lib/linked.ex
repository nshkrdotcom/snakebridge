defmodule SnakeBridge.Observer.Linked do
  @moduledoc "Acquire explicitly selected source evidence with the prepared observer."
  def rust(observer, path, library, symbols) do
    {data, 0} = System.cmd(observer, ["--source", path, library | symbols])
    %{"functions" => functions, "failures" => failures} = JSON.decode!(data)
    true = map_size(failures) == 0 and map_size(functions) == length(symbols)
    digest = Base.encode16(:crypto.hash(:sha256, File.read!(path)), case: :lower)
    Map.new(functions, fn {k, v} -> {k, Map.put(v, "source_sha256", digest)} end)
  end

  def python(exe, rows) do
    script = Application.app_dir(:snakebridge_observer, "priv/python/linked.py")
    {data, 0} = System.cmd(exe, ["-I", script, JSON.encode!(rows)])
    JSON.decode!(data)
  end

  def publish(path, bytes) do
    case File.read(path) do
      {:ok, ^bytes} -> :ok
      _ -> replace(path, bytes)
    end
  end

  defp replace(path, bytes) do
    File.mkdir_p!(Path.dirname(path))
    stage = path <> ".tmp-" <> Base.encode16(:crypto.strong_rand_bytes(12))

    try do
      File.write!(stage, bytes, [:exclusive])
      File.rename!(stage, path)
    after
      File.rm(stage)
    end
  end
end
