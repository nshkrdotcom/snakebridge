defmodule SnakeBridge.Observer.Linked do
  @moduledoc "Acquire explicitly selected source evidence with the prepared observer."
  def rust(observer, path, library, symbols) do
    {data, 0} = System.cmd(observer, ["--source", path, library | symbols])
    %{"functions" => functions, "failures" => failures} = JSON.decode!(data)
    unless failures == %{} and Enum.sort(Map.keys(functions)) == Enum.sort(Enum.map(symbols, &(library <> "::" <> &1))),
      do: raise(ArgumentError, "Rust observation does not match selected symbols")
    digest = Base.encode16(:crypto.hash(:sha256, File.read!(path)), case: :lower)
    Map.new(functions, fn {k, v} -> {k, Map.put(v, "source_sha256", digest)} end)
  end

  def python(exe, rows) do
    script = Application.app_dir(:snakebridge_observer, "priv/python/linked.py")
    {data, 0} = System.cmd(exe, ["-I", script, JSON.encode!(rows)])
    JSON.decode!(data)
  end

  @doc "Seal the complete reviewed target after native compilation. Only the pin is mutable."
  def seal(language, launcher, executable_sha, wrapper, exports, driver) do
    files = %{
      "wrapper.ex" => File.read!(wrapper),
      "exports.json" => File.read!(exports),
      "driver" => File.read!(driver)
    }

    hashes = Map.new(files, fn {name, data} -> {name, digest(data)} end)

    environment =
      if language == "python" do
        script = """
        import json, pathlib, snakebridge_guest, snakepit_guest, sys
        roots = [pathlib.Path(p.__file__).parent for p in (snakebridge_guest, snakepit_guest)]
        print(json.dumps([str(p) for r in roots for p in sorted(r.rglob("*.py"))] +
                         [str(pathlib.Path(sys.prefix) / "pyvenv.cfg")]))
        """

        {result, 0} = System.cmd(launcher, ["-I", "-c", script])
        Map.new(JSON.decode!(result), fn path -> {path, digest(File.read!(path))} end)
      else
        %{}
      end

    manifest =
      JSON.encode!(%{
        "language" => language,
        "files" => hashes,
        "environment" => environment,
        "launcher" => launcher,
        "executable_sha256" => executable_sha,
        "target" => to_string(:erlang.system_info(:system_architecture))
      })

    pin = digest(manifest)
    root = Path.join(Path.dirname(exports), "releases")
    File.mkdir_p!(root)
    dest = Path.join(root, pin)
    artifacts = Map.put(files, "manifest.json", manifest)

    case SnakeBridge.Build.publish(dest, fn stage ->
           for {name, data} <- artifacts,
               do: File.write!(Path.join(stage, name), data, [:exclusive])

           {:ok, pin}
         end) do
      {:ok, ^pin} ->
        :ok

      {:error, :destination_exists} ->
        for {name, data} <- artifacts, do: ^data = File.read!(Path.join(dest, name))
    end

    publish(Path.join(root, language <> ".pin"), pin)
  end

  defp digest(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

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
