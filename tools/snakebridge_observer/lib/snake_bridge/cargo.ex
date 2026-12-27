defmodule SnakeBridge.Observer.Cargo do
  @moduledoc """
  Read one resolved library from a trusted, recorded Cargo metadata graph.
  The graph supplies the crate name and source location. Local filesystem paths
  are acquisition inputs only. A compiled dispatch check is still required.
  """
  def resolve(
        %{"version" => 1, "packages" => packages, "resolve" => %{"nodes" => nodes}},
        %{"package_id" => id, "target" => target, "toolchain" => toolchain, "lockfile" => lock},
        root
      )
      when is_list(packages) and is_list(nodes) do
    with true <- Enum.all?([id, target, toolchain, lock], &(is_binary(&1) and &1 != "")),
         [%{"name" => name, "version" => version, "targets" => targets} = pkg] <-
           Enum.filter(packages, &(&1["id"] == id)),
         [%{"features" => features}] <- Enum.filter(nodes, &(&1["id"] == id)),
         true <- is_list(features) and Enum.all?(features, &is_binary/1),
         [%{"name" => crate, "src_path" => path}] <-
           Enum.filter(targets, &("lib" in &1["kind"] or "rlib" in &1["kind"])),
         true <- Path.type(path) == :absolute,
         {:ok, lock_id} <- fingerprint(Path.expand(lock, root), 16_777_216),
         {:ok, source_id} <- fingerprint(path, 4_194_304) do
      evidence = %{
        "package" => name,
        "version" => version,
        "source" => pkg["source"] || "path",
        "crate" => crate,
        "target" => target,
        "toolchain" => toolchain,
        "features" => Enum.sort(features),
        "lock_sha256" => lock_id,
        "module_sha256" => source_id
      }

      {:ok, crate, path, evidence}
    else
      _ -> {:error, :invalid_cargo_resolution}
    end
  end

  def resolve(_, _, _), do: {:error, :invalid_cargo_resolution}

  defp fingerprint(path, limit) do
    with {:ok, %{type: :regular, size: size}} when size <= limit <- File.stat(path),
         {:ok, bytes} when byte_size(bytes) == size <- SnakeBridge.Build.bounded_read(path, limit) do
      {:ok, :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)}
    else
      _ -> {:error, :invalid_build_input}
    end
  end

  def executable!(artifacts, id, name, main, dir) do
    paths =
      for %{
            "package_id" => ^id,
            "executable" => exe,
            "target" => %{"kind" => ["bin"], "name" => ^name, "src_path" => path}
          } <- artifacts,
          is_binary(exe),
          Path.expand(path) == main,
          Path.dirname(Path.expand(exe)) == dir,
          do: Path.expand(exe)

    case paths do
      [exe] -> exe
      _ -> raise ArgumentError, "no unique host release artifact for #{main}"
    end
  end

  def verify_library!(artifacts, id, unit, dir) do
    crate = unit["crate"]
    deps = Path.join(dir, "deps")

    matches =
      for %{
            "package_id" => ^id,
            "features" => features,
            "filenames" => files,
            "target" => %{"name" => ^crate, "kind" => kinds}
          } <- artifacts,
          Enum.any?(kinds, &(&1 in ["lib", "rlib"])),
          Enum.any?(files, &(Path.dirname(Path.expand(&1)) in [dir, deps])),
          do: Enum.sort(features)

    unless matches == [unit["features"]],
      do:
        raise(
          ArgumentError,
          "#{unit["namespace"]} expected target features #{inspect(unit["features"])}, got #{inspect(matches)}"
        )

    :ok
  end
end
