defmodule SnakeBridge.Observer.NativeTarget do
  @moduledoc false
  alias SnakeBridge.Observer.Command
  @script Path.expand("../../priv/commands/native_target.ps1", __DIR__)
  @external_resource @script

  def target!(powershell \\ nil, powershell_sha256 \\ nil) do
    case :os.type() do
      {:unix, :linux} -> linux!()
      {:win32, _} -> windows!(powershell, powershell_sha256)
      _ -> raise ArgumentError, "unsupported native authoring host"
    end
  end

  @doc false
  def classify!(%{"os" => "windows", "process_machine" => 0, "native_machine" => machine}) do
    case machine do
      0x8664 -> "x86_64-pc-windows-msvc"
      0xAA64 -> "aarch64-pc-windows-msvc"
      _ -> raise ArgumentError, "unsupported Windows native machine"
    end
  end

  def classify!(%{"os" => "linux", "kernel" => kernel, "elf_machine" => machine,
      "elf_class" => 2, "elf_endian" => 1, "wsl" => false, "beam_architecture" => beam}) do
    true = is_binary(beam) and String.starts_with?(beam, kernel <> "-") and String.contains?(beam, "gnu")
    case {kernel, machine} do
      {"x86_64", 62} -> "x86_64-unknown-linux-gnu"
      {"aarch64", 183} -> "aarch64-unknown-linux-gnu"
      _ -> raise ArgumentError, "process and native kernel machine differ"
    end
  end

  def classify!(_), do: raise(ArgumentError, "emulated or unsupported native authoring process")

  defp windows!(powershell, expected) do
    tool = powershell || System.find_executable("powershell.exe") ||
      raise(ArgumentError, "native Windows PowerShell required")
    pid = System.pid() |> String.to_integer()
    script = File.read!(@script)
    true = byte_size(script) <= 16_384
    output = Command.capture!(tool, ["-NoProfile", "-NonInteractive", "-File", @script,
      "-OwnerPid", Integer.to_string(pid)], timeout: 10_000, max_output: 16_384, expected_sha256: expected).output
    true = File.read!(@script) == script
    evidence = JSON.decode!(output)
    true = Enum.sort(Map.keys(evidence)) == ~w(native_machine owner_pid process_machine schema)
    true = evidence["schema"] == "snakebridge.native-machine/1" and evidence["owner_pid"] == pid
    classify!(Map.put(evidence, "os", "windows"))
  end

  defp linux! do
    <<127, "ELF", class, endian, _::binary-size(10), _type::little-16,
      machine::little-16, _::binary>> = File.open!("/proc/self/exe", [:read, :binary], &IO.binread(&1, 64))
    kernel = Command.python_probe!(Command.selected!(:python),
      ["-I", "-B", "-c", "import os;print(os.uname().machine)"], timeout: 2_000, max_output: 4096).output |> String.trim()
    release = File.open!("/proc/sys/kernel/osrelease", [:read, :binary], &IO.binread(&1, 4097))
    true = is_binary(release) and byte_size(release) <= 4096
    classify!(%{"os" => "linux", "kernel" => kernel, "elf_machine" => machine,
      "elf_class" => class, "elf_endian" => endian,
      "beam_architecture" => to_string(:erlang.system_info(:system_architecture)),
      "wsl" => String.contains?(String.downcase(release), "microsoft")})
  end
end
