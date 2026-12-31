defmodule SnakeBridge.Observer.CommandTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Observer.{Command, NativeTarget}

  test "binding command refuses repeated singleton pins and modes before compilation or acquisition" do
    base = ["libraries.json", "--plan", "--tool-receipt", "/actual/tools.json", "--command-output", "/fresh/commands"]
    assert {[_ , _, _], ["libraries.json"]} = Mix.Tasks.Snakebridge.Bind.parse!(base)
    for repeated <- [~w(--plan), ~w(--tool-receipt /second), ~w(--command-output /other)] do
      argv = base ++ repeated
      assert_raise MatchError, fn -> Mix.Tasks.Snakebridge.Bind.parse!(argv) end
    end
    assert_raise ArgumentError, fn -> Mix.Tasks.Snakebridge.Bind.parse!(base ++ ["--prepare"]) end
  end

  test "one closed signing schema requires all native owner pins in both language profiles" do
    profile = %{"policy_id" => "parser-only", "powershell" => Path.expand("fixture-powershell.exe"),
      "signtool" => Path.expand("fixture-signtool.exe"), "release_script" => Path.expand("fixture-release.ps1"),
      "publisher_thumbprint" => String.duplicate("A", 40), "store_location" => "CurrentUser",
      "store_name" => "My", "timestamp_url" => "https://timestamp.invalid/fixture"}
    pins = ~w(powershell_sha256 signtool_sha256 release_script_sha256 native_scope_sha256 native_scope_shell_sha256 native_scope_powershell_sha256)
    profile = Enum.reduce(pins, profile, &Map.put(&2, &1, String.duplicate("0", 64)))
    document = %{"schema" => "snakebridge.windows-signing/1", "profiles" => %{"python" => profile, "rust" => profile}}
    for selected <- ~w(python rust) do
      assert SnakeBridge.Observer.Signing.policy!(document, selected) == profile
      unused = if selected == "python", do: "rust", else: "python"
      for missing <- ~w(native_scope_sha256 native_scope_shell_sha256 native_scope_powershell_sha256) do
        invalid = put_in(document, ["profiles", unused], Map.delete(profile, missing))
        assert_raise ArgumentError, fn -> SnakeBridge.Observer.Signing.policy!(invalid, selected) end
      end
    end
  end

  defp directory do
    root = Path.join(System.tmp_dir!(), "bridge-author-command-" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower))
    File.mkdir!(root)
    root
  end
  defp python! do
    System.find_executable(if(match?({:win32, _}, :os.type()), do: "python.exe", else: "python3.13")) ||
      flunk("actual Python3.13 required for the finite authoring owner")
  end

  test "actual child output, root exit, EOF and owner DOWN are joined before success" do
    root = directory()
    result = Command.capture!(python!(), ["-I", "-B", "-c", "import sys; assert sys.version_info >= (3,13); print('actual-child')"],
      audit: root, timeout: 5000, python: python!())
    assert result.output == "actual-child\n" or result.output == "actual-child\r\n"
    assert result.root_exit_observed and result.owner_down_observed and result.output_complete
    assert result.exit_status == 0 and is_integer(result.os_pid)
    assert File.regular?(Path.join(root, result.command_id <> ".acquired.json"))
    assert File.regular?(Path.join(root, result.command_id <> ".owner-down.json"))
    File.rm_rf!(root)
  end

  test "a known child failure cannot be reclassified as successful capture" do
    root = directory()
    assert_raise ArgumentError, fn ->
      Command.capture!(python!(), ["-I", "-B", "-c", "import sys; sys.exit(7)"], audit: root, timeout: 5000, python: python!())
    end
    [path] = Path.wildcard(Path.join(root, "*.joined.json"))
    record = path |> File.read!() |> JSON.decode!()
    assert record["root_exit_observed"] and record["exit_status"] == 7
    [original] = record["ownership"]["commands"]
    assert original["target"]["exit_code"] == 7 and original["target"]["wait_observed"]
    assert original["scope"]["original_scope_observed"]
    assert record["output_complete"]
    File.rm_rf!(root)
  end

  test "native machine discrimination accepts both native architectures and refuses emulation" do
    assert "x86_64-pc-windows-msvc" == NativeTarget.classify!(%{"os" => "windows", "process_machine" => 0, "native_machine" => 0x8664})
    assert "aarch64-pc-windows-msvc" == NativeTarget.classify!(%{"os" => "windows", "process_machine" => 0, "native_machine" => 0xAA64})
    assert_raise ArgumentError, fn -> NativeTarget.classify!(%{"os" => "windows", "process_machine" => 0x8664, "native_machine" => 0xAA64}) end
    for {kernel, machine} <- [{"x86_64", 62}, {"aarch64", 183}] do
      evidence = %{"os" => "linux", "kernel" => kernel, "elf_machine" => machine,
        "elf_class" => 2, "elf_endian" => 1, "beam_architecture" => kernel <> "-unknown-linux-gnu", "wsl" => false}
      assert kernel <> "-unknown-linux-gnu" == NativeTarget.classify!(evidence)
      assert_raise ArgumentError, fn -> NativeTarget.classify!(%{evidence | "wsl" => true}) end
    end
  end
end
