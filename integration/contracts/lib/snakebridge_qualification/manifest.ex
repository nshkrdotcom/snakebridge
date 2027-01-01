defmodule SnakeBridge.Qualification.Manifest do
  @moduledoc false
  @excluded ~w(.git _build deps target .venv __pycache__ .pytest_cache .mypy_cache .ruff_cache .DS_Store)
  @max_file 67_108_864
  def hash(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  def canonical(value), do: SnakeBridge.Compiler.Identity.ordered_json(value)
  def digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  def id?(value),
    do:
      is_binary(value) and byte_size(value) in 1..128 and
        Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/, value)

  def exact!(value, keys) when is_map(value) do
    true = Enum.sort(Map.keys(value)) == Enum.sort(keys)
    value
  end

  def json!(path, limit \\ 4_194_304), do: path |> bytes!(limit) |> decode!()

  def decode!(bytes) when is_binary(bytes) and byte_size(bytes) <= 4_194_304 do
    {value, _, ""} =
      :json.decode(bytes, nil, %{
        null: nil,
        object_start: fn _ -> %{} end,
        object_push: fn key, value, acc ->
          false = Map.has_key?(acc, key)
          Map.put(acc, key, value)
        end,
        object_finish: fn object, acc -> {object, acc} end
      })

    value
  end

  def bytes!(path, limit \\ @max_file) do
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
    true = size <= limit

    File.open!(path, [:read, :binary], fn io ->
      bytes =
        case IO.binread(io, limit + 1) do
          :eof -> ""
          bytes -> bytes
        end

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

    File.open!(path, [:write, :binary, :exclusive], fn io ->
      :ok = IO.binwrite(io, bytes)
      :ok = :file.sync(io)
    end)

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

    true =
      length(names) <= 16_384 and length(Enum.uniq_by(names, &String.downcase/1)) == length(names)

    Enum.reduce(names, acc, fn name, rows ->
      path = if relative == "", do: name, else: relative <> "/" <> name

      if checkout_exclusions? and
           (name in @excluded or
              path in [
                "integration/contracts/qualification/results",
                "integration/contracts/generated",
                "integration/contracts/guest/src",
                "examples/generated",
                "examples/rust/generated"
              ]) do
        rows
      else
        case File.lstat!(Path.join(root, path)) do
          %{type: :directory} ->
            walk(root, path, depth + 1, rows, checkout_exclusions?)

          %{type: :regular, size: size} when size <= @max_file ->
            [
              %{"path" => path, "bytes" => size, "sha256" => hash(bytes!(Path.join(root, path)))}
              | rows
            ]

          _ ->
            raise ArgumentError, "non-regular frozen source entry"
        end
      end
    end)
  end

  def verify_tree!(root, expected), do: true = tree!(root) == expected
  def verify_complete_tree!(root, expected), do: true = complete_tree!(root) == expected

  def outside!(path, roots) do
    path = Path.expand(path)

    true =
      Enum.all?(roots, fn root ->
        root = Path.expand(root)
        path != root and not String.starts_with?(path, root <> "/")
      end)

    path
  end

  def host! do
    case :os.type() do
      {:unix, :linux} -> "linux"
      {:win32, _} -> "windows"
      _ -> raise "unsupported native host"
    end
  end

  def target!, do: native_identity!()["target"]

  def native_identity! do
    os = host!()
    beam = to_string(:erlang.system_info(:system_architecture))
    true = :erlang.system_info(:wordsize) == 8

    {architecture, observation, probe} =
      case os do
        "linux" ->
          # /proc/self/exe is the running VM, not a caller-supplied binary path.
          {:ok, io} = :file.open(~c"/proc/self/exe", [:read, :binary, :raw])

          header =
            try do
              {:ok, bytes} = :file.pread(io, 0, 20)
              bytes
            after
              :ok = :file.close(io)
            end

          <<0x7F, "ELF", 2, 1, _::binary-size(12), machine::little-unsigned-16>> = header

          architecture =
            case machine do
              62 -> "x86_64"
              183 -> "aarch64"
            end

          executable =
            System.find_executable("uname") || raise "native kernel query tool unavailable"

          command =
            SnakeBridge.Qualification.Command.run(
              Path.expand(executable),
              ["-m"],
              File.cwd!(),
              10_000,
              4096
            )

          true = command.status == "passed" and command.cleanup == "root_exit_observed"
          kernel_machine = String.trim(command.output)
          true = kernel_machine == architecture and String.starts_with?(beam, architecture)
          true = String.contains?(beam, "linux-gnu")
          kernel = File.read!("/proc/sys/kernel/osrelease")

          true =
            byte_size(kernel) <= 4096 and
              not String.contains?(String.downcase(kernel), "microsoft")

          {architecture,
           %{
             "elf_machine" => machine,
             "kernel_machine" => kernel_machine,
             "kernel_release" => String.trim(kernel),
             "header_sha256" => hash(header)
           },
           Map.drop(command, [:output]) |> Map.new(fn {key, value} -> {to_string(key), value} end)}

        "windows" ->
          script = Path.expand("../../qualification/native-host.ps1", __DIR__)

          executable =
            System.find_executable("powershell.exe") ||
              raise "native Windows PowerShell unavailable"

          pid = to_string(:os.getpid())
          true = Regex.match?(~r/\A[1-9][0-9]*\z/, pid)

          command =
            SnakeBridge.Qualification.Command.run(
              Path.expand(executable),
              ["-NoProfile", "-NonInteractive", "-File", script, "-TargetProcessId", pid],
              File.cwd!(),
              10_000,
              4096
            )

          true = command.status == "passed" and command.cleanup == "root_exit_observed"
          observed = command.output |> String.trim() |> decode!()

          exact!(
            observed,
            ~w(schema process_id process_machine native_machine architecture emulated)
          )

          true =
            observed["schema"] == "snakebridge.native-machine/1" and
              observed["process_id"] == String.to_integer(pid)

          true = observed["process_machine"] == 0 and observed["emulated"] == false

          architecture =
            case observed["native_machine"] do
              0x8664 -> "x86_64"
              0xAA64 -> "aarch64"
            end

          true = observed["architecture"] == architecture
          true = String.starts_with?(beam, architecture) or String.starts_with?(beam, "win32")

          probe =
            Map.drop(command, [:output])
            |> Map.new(fn {key, value} -> {to_string(key), value} end)

          {architecture, observed, Map.put(probe, "source_sha256", hash(bytes!(script)))}
      end

    target = architecture <> if(os == "linux", do: "-unknown-linux-gnu", else: "-pc-windows-msvc")

    %{
      "schema" => "snakebridge.native-host/1",
      "os" => os,
      "target" => target,
      "architecture" => architecture,
      "beam_architecture" => beam,
      "wordsize" => 8,
      "native" => true,
      "emulated" => false,
      "observation" => observation,
      "probe" => probe
    }
  end

  def native_identity_valid!(identity, target) do
    exact!(
      identity,
      ~w(schema os target architecture beam_architecture wordsize native emulated observation probe)
    )

    true = identity["schema"] == "snakebridge.native-host/1" and identity["target"] == target

    true =
      identity["native"] == true and identity["emulated"] == false and identity["wordsize"] == 8

    true = identity["architecture"] in ~w(x86_64 aarch64)

    suffix =
      case identity["os"] do
        "linux" -> "-unknown-linux-gnu"
        "windows" -> "-pc-windows-msvc"
      end

    true = target == identity["architecture"] <> suffix
    probe = identity["probe"]
    keys = ~w(argv cleanup elapsed_ms executable_sha256 exit_code original_os_pid reason status)
    exact!(probe, if(identity["os"] == "windows", do: ["source_sha256" | keys], else: keys))

    true =
      probe["status"] == "passed" and probe["cleanup"] == "root_exit_observed" and
        probe["exit_code"] == 0

    true = digest?(probe["executable_sha256"]) and probe["reason"] == "exit"
    true = is_integer(probe["original_os_pid"]) and probe["original_os_pid"] > 0
    true = is_integer(probe["elapsed_ms"]) and probe["elapsed_ms"] >= 0 and is_list(probe["argv"])

    true =
      is_binary(identity["beam_architecture"]) and
        byte_size(identity["beam_architecture"]) in 1..256

    observed = identity["observation"]

    case identity["os"] do
      "linux" ->
        exact!(observed, ~w(elf_machine kernel_machine kernel_release header_sha256))

        true =
          observed["elf_machine"] == if(identity["architecture"] == "x86_64", do: 62, else: 183)

        true =
          observed["kernel_machine"] == identity["architecture"] and
            digest?(observed["header_sha256"])

        true = probe["argv"] == ["-m"]

        true =
          String.starts_with?(identity["beam_architecture"], identity["architecture"]) and
            String.contains?(identity["beam_architecture"], "linux-gnu")

        true =
          is_binary(observed["kernel_release"]) and
            byte_size(observed["kernel_release"]) in 1..4096

        false = String.contains?(String.downcase(observed["kernel_release"]), "microsoft")

      "windows" ->
        exact!(
          observed,
          ~w(schema process_id process_machine native_machine architecture emulated)
        )

        true = observed["schema"] == "snakebridge.native-machine/1" and observed["process_id"] > 0
        true = observed["process_machine"] == 0 and observed["emulated"] == false
        true = observed["architecture"] == identity["architecture"]

        true =
          observed["native_machine"] ==
            if(identity["architecture"] == "x86_64", do: 0x8664, else: 0xAA64)

        true = digest?(probe["source_sha256"])
    end

    identity
  end

  def verify_native_identity!(captured) do
    native_identity_valid!(captured, captured["target"])
    actual = native_identity!()
    true = Map.drop(actual, ~w(observation probe)) == Map.drop(captured, ~w(observation probe))

    true =
      Map.drop(actual["observation"], ["process_id"]) ==
        Map.drop(captured["observation"], ["process_id"])

    true = actual["probe"]["executable_sha256"] == captured["probe"]["executable_sha256"]
    true = actual["probe"]["source_sha256"] == captured["probe"]["source_sha256"]
    :ok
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

    true =
      is_list(environment) and length(environment) <= 32 and
        Enum.all?(environment, fn {key, value} ->
          is_binary(key) and is_binary(value) and byte_size(key) <= 128 and
            byte_size(value) <= 4096 and
            not String.contains?(key, ["=", <<0>>]) and not String.contains?(value, <<0>>)
        end)

    # Child-only setting: observing/generating a binding must not rewrite the
    # bytecode files committed by the complete private-environment capture.
    environment =
      environment |> Map.new() |> Map.put("PYTHONDONTWRITEBYTECODE", "1") |> Map.to_list()

    true = length(environment) <= 32
    # Erlang runs Windows batch launchers through cmd.exe. Refuse shell syntax
    # in these explicit host paths/arguments before creating the process.
    if :os.type() == {:win32, :nt} and
         String.downcase(Path.extname(executable)) in ~w(.bat .cmd .com) do
      true =
        Enum.all?([executable, directory | args], fn text ->
          not String.contains?(text, ["%", "!", "&", "|", "<", ">", "^", "\"", "\r", "\n"])
        end)
    end

    started = System.monotonic_time(:millisecond)

    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        :use_stdio,
        :stderr_to_stdout,
        :hide,
        {:args, args},
        {:cd, Path.expand(directory)},
        {:env,
         Enum.map(environment, fn {key, value} ->
           {String.to_charlist(key), String.to_charlist(value)}
         end)}
      ])

    pid =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> pid
        _ -> nil
      end

    try do
      wait(port, started + timeout_ms, limit, [], 0)
      |> Map.merge(%{
        executable_sha256:
          SnakeBridge.Qualification.Manifest.hash(
            SnakeBridge.Qualification.Manifest.bytes!(executable, 536_870_912)
          ),
        argv: args,
        elapsed_ms: System.monotonic_time(:millisecond) - started,
        original_os_pid: pid
      })
    after
      if Port.info(port), do: Port.close(port)
    end
  end

  defp wait(port, ends, limit, parts, size) do
    remaining = max(0, ends - System.monotonic_time(:millisecond))

    receive do
      {^port, {:data, bytes}} when size + byte_size(bytes) <= limit ->
        wait(port, ends, limit, [bytes | parts], size + byte_size(bytes))

      {^port, {:data, _}} ->
        %{
          status: "failed",
          reason: "output_limit",
          cleanup: "unresolved",
          output: IO.iodata_to_binary(Enum.reverse(parts))
        }

      {^port, {:exit_status, code}} ->
        %{
          status: if(code == 0, do: "passed", else: "failed"),
          reason: "exit",
          exit_code: code,
          cleanup: "root_exit_observed",
          output: IO.iodata_to_binary(Enum.reverse(parts))
        }
    after
      remaining ->
        %{
          status: "failed",
          reason: "deadline",
          cleanup: "unresolved",
          output: IO.iodata_to_binary(Enum.reverse(parts))
        }
    end
  end
end
