defmodule SnakeBridge.Qualification.NativeTargetTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Qualification.NativeTarget

  test "Windows qualifies the actual owner and refuses each emulated process kind" do
    assert NativeTarget.classify!(%{"os" => "windows", "process_machine" => 0,
      "native_machine" => 0x8664}) == "x86_64-pc-windows-msvc"
    assert NativeTarget.classify!(%{"os" => "windows", "process_machine" => 0,
      "native_machine" => 0xAA64}) == "aarch64-pc-windows-msvc"
    for process <- [0x14C, 0x8664, 0xAA64], native <- [0x8664, 0xAA64] do
      assert_raise ArgumentError, fn -> NativeTarget.classify!(%{"os" => "windows",
        "process_machine" => process, "native_machine" => native}) end
    end
  end

  test "Linux requires the kernel and actual executable to agree" do
    for {kernel, machine, target} <- [{"x86_64", 62, "x86_64-unknown-linux-gnu"},
                                     {"aarch64", 183, "aarch64-unknown-linux-gnu"}] do
      actual = %{"os" => "linux", "kernel" => kernel, "elf_machine" => machine,
        "elf_class" => 2, "elf_endian" => 1, "wsl" => false, "beam_architecture" => kernel <> "-pc-linux-gnu"}
      assert NativeTarget.classify!(actual) == target
      for changed <- [%{"wsl" => true}, %{"elf_class" => 1}, %{"elf_endian" => 2},
                      %{"elf_machine" => 0}, %{"kernel" => "unknown"}, %{"beam_architecture" => "emulated-other-linux-gnu"}] do
        assert_raise ArgumentError, fn -> NativeTarget.classify!(Map.merge(actual, changed)) end
      end
    end
  end
end
