defmodule SnakeBridge.Observer.AuthoringEnvironment do
  @moduledoc "Exact author-time Python environment, kept distinct from the execution environment."
  alias SnakeBridge.Compiler.Identity
  @maximum_files 100_000
  @maximum_file 67_108_864

  def capture!(root, executable) do
    root = absolute!(root)
    executable = absolute!(executable)
    relative = Path.relative_to(executable, root)
    true = relative != executable and Path.type(relative) == :relative
    true = Path.split(relative) |> Enum.all?(&(&1 not in [".", ".."]))
    %{type: :directory} = File.lstat!(root)
    {rows, _count} = walk(root, "", 0, [], 0)
    rows = Enum.sort_by(rows, & &1["path"])
    true = rows != [] and length(Enum.uniq_by(rows, &String.downcase(&1["path"]))) == length(rows)
    route = String.replace(relative, "\\", "/")
    row = Enum.find(rows, &(&1["path"] == route)) || raise ArgumentError, "observer interpreter is outside its frozen environment"
    %{"root" => root, "executable" => %{"path" => executable, "sha256" => row["sha256"]},
      "inventory" => rows}
  end

  def identity(record) do
    %{"executable_sha256" => record["executable"]["sha256"], "inventory" => record["inventory"]}
    |> Identity.ordered_json() |> digest()
  end

  def verify!(root, executable, expected) do
    true = is_binary(expected) and Regex.match?(~r/\A[0-9a-f]{64}\z/, expected)
    record = capture!(root, executable)
    true = identity(record) == expected
    Map.put(record, "sha256", expected)
  end

  defp walk(root, relative, depth, rows, count) do
    true = depth <= 64 and count <= @maximum_files
    names = File.ls!(Path.join(root, relative)) |> Enum.sort()
    true = length(names) <= 16_384 and length(Enum.uniq_by(names, &String.downcase/1)) == length(names)
    Enum.reduce(names, {rows, count}, fn name, {rows, count} ->
      true = name not in [".", ".."] and not String.contains?(name, ["/", "\\", <<0>>])
      path = if relative == "", do: name, else: relative <> "/" <> name
      absolute = Path.join(root, path)
      case File.lstat!(absolute) do
        %{type: :directory} -> walk(root, path, depth + 1, rows, count)
        %{type: :regular, size: size} when size <= @maximum_file ->
          true = count < @maximum_files
          bytes = File.open!(absolute, [:read, :binary], fn io ->
            case IO.binread(io, @maximum_file + 1) do :eof -> ""; value -> value end
          end)
          true = is_binary(bytes) and byte_size(bytes) == size
          {[%{"path" => path, "bytes" => size, "sha256" => digest(bytes)} | rows], count + 1}
        _ -> raise ArgumentError, "linked or non-regular authoring environment entry"
      end
    end)
  end

  defp absolute!(path) do
    true = is_binary(path) and Path.type(path) == :absolute and byte_size(path) in 1..4096
    true = Path.expand(path) == path
    Enum.reduce(Path.split(path), "", fn part, parent ->
      current = if parent == "", do: part, else: Path.join(parent, part)
      true = File.lstat!(current).type != :symlink
      current
    end)
    path
  end
  defp digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
