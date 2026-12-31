defmodule SnakeBridge.Qualification.Manifest do
  @moduledoc false
  @excluded ~w(.git _build deps target .venv __pycache__ .pytest_cache .mypy_cache .ruff_cache .DS_Store)
  @max_file 67_108_864
  def hash(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  def canonical(value), do: SnakeBridge.Compiler.Identity.ordered_json(value)
  def digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)
  def id?(value), do: is_binary(value) and byte_size(value) in 1..128 and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/, value)
  def exact!(value, keys) when is_map(value) do
    true = Enum.sort(Map.keys(value)) == Enum.sort(keys)
    value
  end
  def json!(path, limit \\ 4_194_304), do: path |> bytes!(limit) |> decode!()
  def decode!(bytes) when is_binary(bytes) and byte_size(bytes) <= 4_194_304 do
    {value, _, ""} = :json.decode(bytes, nil, %{null: nil, object_start: fn _ -> %{} end,
      object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
      object_finish: fn object, acc -> {object, acc} end})
    value
  end
  def bytes!(path, limit \\ @max_file) do
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
    true = size <= limit
    File.open!(path, [:read, :binary], fn io ->
      bytes = case IO.binread(io, limit + 1) do :eof -> ""; bytes -> bytes end
      true = is_binary(bytes) and byte_size(bytes) == size
      bytes
    end)
  end
  def commitment!(path), do: %{"path" => path, "sha256" => hash(bytes!(path))}
  def verify!(%{"path" => path, "sha256" => expected}) do
    true = digest?(expected) and hash(bytes!(path)) == expected
    :ok
  end
  def write!(path, value) do
    bytes = canonical(value)
    true = byte_size(bytes) <= 4_194_304
    File.mkdir_p!(Path.dirname(path))
    File.open!(path, [:write, :binary, :exclusive], fn io -> :ok = IO.binwrite(io, bytes); :ok = :file.sync(io) end)
    path
  end
  def tree!(root), do: inventory!(root, true)
  def complete_tree!(root), do: inventory!(root, false)
  defp inventory!(root, checkout_exclusions?) do
    root = Path.expand(root)
    {:ok, %{type: :directory}} = File.lstat(root)
    rows = walk(root, "", 0, [], checkout_exclusions?) |> Enum.sort_by(& &1["path"])
    true = length(rows) <= 100_000
    true = length(Enum.uniq_by(rows, &String.downcase(&1["path"]))) == length(rows)
    rows
  end
  defp walk(root, relative, depth, acc, checkout_exclusions?) do
    true = depth <= 64 and length(acc) <= 100_000
    directory = Path.join(root, relative)
    names = File.ls!(directory) |> Enum.sort()
    true = length(names) <= 16_384 and length(Enum.uniq_by(names, &String.downcase/1)) == length(names)
    Enum.reduce(names, acc, fn name, rows ->
      path = if relative == "", do: name, else: relative <> "/" <> name
      if checkout_exclusions? and (name in @excluded or path in ["integration/contracts/qualification/results", "integration/contracts/generated", "integration/contracts/guest/src", "examples/generated", "examples/rust/generated"]) do
        rows
      else
        case File.lstat!(Path.join(root, path)) do
          %{type: :directory} -> walk(root, path, depth + 1, rows, checkout_exclusions?)
          %{type: :regular, size: size} when size <= @max_file ->
            [%{"path" => path, "bytes" => size, "sha256" => hash(bytes!(Path.join(root, path)))} | rows]
          _ -> raise ArgumentError, "non-regular frozen source entry"
        end
      end
    end)
  end
  def verify_tree!(root, expected), do: true = tree!(root) == expected
  def verify_complete_tree!(root, expected), do: true = complete_tree!(root) == expected
  def outside!(path, roots) do
    path = Path.expand(path)
    true = Enum.all?(roots, fn root -> root = Path.expand(root); path != root and not String.starts_with?(path, root <> "/") end)
    path
  end
  def host! do
    case :os.type() do {:unix,:linux} -> "linux"; {:win32,_} -> "windows"; _ -> raise "unsupported native host" end
  end
  def target! do
    arch = to_string(:erlang.system_info(:system_architecture))
    cond do
      String.starts_with?(arch,"x86_64") and host!()=="linux" -> "x86_64-unknown-linux-gnu"
      String.starts_with?(arch,"aarch64") and host!()=="linux" -> "aarch64-unknown-linux-gnu"
      (String.starts_with?(arch,"win32") or String.starts_with?(arch,"x86_64")) and host!()=="windows" ->
        case :erlang.system_info(:wordsize) do 8 -> windows_target!(); _ -> raise "unsupported pointer width" end
      String.starts_with?(arch,"aarch64") and host!()=="windows" -> "aarch64-pc-windows-msvc"
      true -> raise "unsupported native target"
    end
  end
  defp windows_target! do
    # Actual native OS architecture; WOW64/emulation cannot fill the ARM64 cell.
    if System.get_env("PROCESSOR_ARCHITEW6432") not in [nil, ""], do: raise "emulated Windows VM cannot qualify native target"
    case System.get_env("PROCESSOR_ARCHITECTURE") do "AMD64" -> "x86_64-pc-windows-msvc"; "ARM64" -> "aarch64-pc-windows-msvc"; _ -> raise "unknown Windows native architecture" end
  end
end

defmodule SnakeBridge.Qualification.Command do
  @moduledoc false
  # Every child has an absolute end and bounded retained output. Timeout is an
  # unresolved tool ownership fact, never a forged native cleanup receipt.
  def run(executable, args, directory, timeout_ms, limit \\ 4_194_304, environment \\ []) do
    true = Path.type(executable) == :absolute and is_list(args) and length(args) <= 128
    true = Enum.all?(args, &(is_binary(&1) and byte_size(&1) <= 4096))
    true = timeout_ms in 1..600_000 and limit in 1..16_777_216
    true = is_list(environment) and length(environment) <= 32 and Enum.all?(environment, fn {key, value} ->
      is_binary(key) and is_binary(value) and byte_size(key) <= 128 and byte_size(value) <= 4096 and
        not String.contains?(key, ["=", <<0>>]) and not String.contains?(value, <<0>>)
    end)
    # Child-only setting: observing/generating a binding must not rewrite the
    # bytecode files committed by the complete private-environment capture.
    environment = environment |> Map.new() |> Map.put("PYTHONDONTWRITEBYTECODE", "1") |> Map.to_list()
    true = length(environment) <= 32
    # Erlang runs Windows batch launchers through cmd.exe. Refuse shell syntax
    # in these explicit host paths/arguments before creating the process.
    if :os.type() == {:win32, :nt} and String.downcase(Path.extname(executable)) in ~w(.bat .cmd .com) do
      true = Enum.all?([executable, directory | args], fn text ->
        not String.contains?(text, ["%", "!", "&", "|", "<", ">", "^", "\"", "\r", "\n"])
      end)
    end
    started = System.monotonic_time(:millisecond)
    port = Port.open({:spawn_executable, executable}, [:binary, :exit_status, :use_stdio,
      :stderr_to_stdout, :hide, {:args,args}, {:cd,Path.expand(directory)},
      {:env, Enum.map(environment, fn {key, value} -> {String.to_charlist(key), String.to_charlist(value)} end)}])
    pid = case Port.info(port,:os_pid) do {:os_pid,pid} -> pid; _ -> nil end
    try do
      wait(port,started+timeout_ms,limit,[],0)
      |> Map.merge(%{executable_sha256: SnakeBridge.Qualification.Manifest.hash(SnakeBridge.Qualification.Manifest.bytes!(executable, 536_870_912)),
          argv: args, elapsed_ms: System.monotonic_time(:millisecond)-started, original_os_pid: pid})
    after
      if Port.info(port), do: Port.close(port)
    end
  end
  defp wait(port,ends,limit,parts,size) do
    remaining = max(0,ends-System.monotonic_time(:millisecond))
    receive do
      {^port,{:data,bytes}} when size+byte_size(bytes)<=limit -> wait(port,ends,limit,[bytes|parts],size+byte_size(bytes))
      {^port,{:data,_}} -> %{status: "failed", reason: "output_limit", cleanup: "unresolved", output: IO.iodata_to_binary(Enum.reverse(parts))}
      {^port,{:exit_status,code}} -> %{status: if(code==0,do: "passed",else: "failed"), reason: "exit", exit_code: code, cleanup: "root_exit_observed", output: IO.iodata_to_binary(Enum.reverse(parts))}
    after
      remaining -> %{status: "failed", reason: "deadline", cleanup: "unresolved", output: IO.iodata_to_binary(Enum.reverse(parts))}
    end
  end
end
