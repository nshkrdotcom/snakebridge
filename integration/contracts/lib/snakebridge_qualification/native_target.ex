defmodule SnakeBridge.Qualification.NativeTarget do
  @moduledoc false
  alias SnakeBridge.Qualification.{Command, Manifest}
  @script Path.expand("../../fixtures/foundation/native_target.ps1", __DIR__)

  def target! do
    observation!() |> classify!()
  end

  def observation! do
    case :os.type() do
      {:unix, :linux} -> linux!()
      {:win32, _} -> windows!()
      _ -> raise ArgumentError, "unsupported native host"
    end
  end

  def classify!(%{"os" => "windows", "process_machine" => 0, "native_machine" => machine}) do
    case machine do
      0x8664 -> "x86_64-pc-windows-msvc"
      0xAA64 -> "aarch64-pc-windows-msvc"
      _ -> raise ArgumentError, "unsupported Windows native machine"
    end
  end

  def classify!(%{"os" => "linux", "kernel" => kernel, "elf_machine" => machine,
                  "elf_class" => 2, "elf_endian" => 1, "wsl" => false, "beam_architecture" => beam}) do
    unless is_binary(beam) and String.starts_with?(beam, kernel <> "-"),
      do: raise(ArgumentError, "BEAM target differs from its actual process/native machine")
    case {kernel, machine} do
      {"x86_64", 62} -> "x86_64-unknown-linux-gnu"
      {"aarch64", 183} -> "aarch64-unknown-linux-gnu"
      _ -> raise ArgumentError, "process and native kernel machine differ"
    end
  end

  def classify!(_), do: raise(ArgumentError, "emulated or unsupported native process")

  defp windows! do
    script = Manifest.bytes!(@script, 16_384)
    tool = System.find_executable("powershell.exe") || raise ArgumentError, "native Windows PowerShell required"
    pid = System.pid() |> String.to_integer()
    result = Command.run(Path.expand(tool), ["-NoProfile", "-NonInteractive", "-File", @script,
      "-OwnerPid", Integer.to_string(pid)], File.cwd!(), 10_000, 16_384)
    true = result.status == "passed" and result.cleanup == "root_exit_observed" and result.exit_code == 0
    evidence = Manifest.decode!(result.output)
    Manifest.exact!(evidence, ~w(schema owner_pid process_machine native_machine))
    true = evidence["schema"] == "snakebridge.native-machine/1" and evidence["owner_pid"] == pid
    evidence |> Map.put("os", "windows") |> Map.put("probe_sha256", Manifest.hash(script))
      |> Map.put("command", Map.delete(result, :output))
  end

  defp linux! do
    # /proc/self/exe addresses this actual BEAM process. The ELF machine is
    # independent of tool version strings and architecture environment values.
    <<127, "ELF", class, endian, _::binary-size(10), _type::little-16,
      machine::little-16, _::binary>> = File.open!("/proc/self/exe", [:read, :binary], &IO.binread(&1, 64))
    tool = System.find_executable("uname") || raise ArgumentError, "native uname required"
    result = Command.run(Path.expand(tool), ["-m"], File.cwd!(), 2_000, 4096)
    true = result.status == "passed" and result.cleanup == "root_exit_observed" and result.exit_code == 0
    release = File.read!("/proc/sys/kernel/osrelease")
    true = byte_size(release) <= 4096
    %{"os" => "linux", "kernel" => String.trim(result.output), "elf_machine" => machine,
      "beam_architecture" => to_string(:erlang.system_info(:system_architecture)),
      "elf_class" => class, "elf_endian" => endian, "owner_pid" => String.to_integer(System.pid()),
      "wsl" => String.contains?(String.downcase(release), "microsoft"),
      "command" => Map.delete(result, :output)}
  end
end
