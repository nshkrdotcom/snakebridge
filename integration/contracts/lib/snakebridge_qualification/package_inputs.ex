defmodule SnakeBridge.Qualification.PackageInputs do
  @moduledoc "Read-only validation of the canonical DIST-C05 artifact handoff consumed by FFI."
  alias SnakeBridge.Qualification.Manifest
  @graphs ~w(neutral runtime-only direct independent both-providers pooled-independent remote-only external-service authoring cargo-local cargo-tls python-wheel python-sdist)

  def verify!(artifacts_path, results_path) do
    original = Manifest.json!(artifacts_path)
    result = Manifest.json!(results_path)
    true = original["schema"] == "snake.packages.artifacts/1" and original["state"] == "packaged_not_verified"
    true = result["schema"] == "snake.packages.results/1" and result["state"] == "executed_passed" and result["selection"] == "all"
    true = result["artifacts_sha256"] == Manifest.hash(Manifest.bytes!(artifacts_path))
    true = result["native"] == original["native"] and original["native"]["target"] == Manifest.target!()
    true = is_list(result["results"]) and length(result["results"]) == length(@graphs)
    true = Enum.sort(Enum.map(result["results"], & &1["graph"])) == Enum.sort(@graphs)
    true = Enum.all?(result["results"], &(&1["state"] == "executed_passed"))
    true = is_list(original["source_roots"]) and length(original["source_roots"]) == 3
    true = is_list(original["staging_roots"]) and original["staging_roots"] != []
    for path <- original["source_roots"] ++ original["staging_roots"] do
      true = Path.type(path) == :absolute
      {:error, :enoent} = File.lstat(path)
    end
    original_root = Path.expand(original["root"])
    capsule = Path.dirname(Path.expand(artifacts_path))
    crates = original["artifacts"]["cargo"]
    true = Enum.sort(Enum.map(crates, & &1["name"])) == ~w(snakebridge-guest snakepit-guest snakepit-wire)
    Enum.map(crates, fn artifact ->
      root = relocate!(artifact["root"], original_root, capsule)
      for key <- ~w(archive workspace_lock) do
        pinned = Map.fetch!(artifact, key)
        path = relocate!(pinned["path"], original_root, capsule)
        Manifest.verify!(%{"path" => path, "sha256" => pinned["sha256"]})
        true = byte_size(Manifest.bytes!(path)) == pinned["bytes"]
      end
      verify_inventory!(root, artifact["inventory"])
      Map.put(artifact, "root", root)
    end)
  end

  def verify_inventory!(root,inventory) do
    actual = Manifest.complete_tree!(root)
    expected=Enum.map(inventory,&Map.take(&1,~w(path bytes sha256))) |> Enum.sort_by(& &1["path"])
    true=actual==expected
    if Manifest.host!() == "linux" do
      for row <- inventory do
        mode = File.lstat!(Path.join(root, row["path"])).mode
        actual_mode = if Bitwise.band(mode, 0o111) == 0, do: "0o644", else: "0o755"
        true = actual_mode == row["mode"]
      end
    end
    :ok
  end

  defp relocate!(path, original, capsule) do
    true = is_binary(path) and Path.type(path) == :absolute
    relative = Path.relative_to(Path.expand(path), original)
    true = relative != path and Path.type(relative) == :relative
    true = Enum.all?(Path.split(relative), &(&1 not in ["", ".", ".."]))
    resolved = Path.join(capsule, relative)
    # Follow no link while resolving the artifact. The capsule is an explicit
    # verified input; a reparse/symlink substitution cannot become another root.
    for prefix <- prefixes(Path.expand(resolved)) do
      %{type: type} = File.lstat!(prefix)
      true = type in [:directory, :regular]
    end
    resolved
  end
  defp prefixes(path) do
    path |> Path.split() |> Enum.scan(&Path.join(&2, &1))
  end
end
