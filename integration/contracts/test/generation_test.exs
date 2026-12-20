defmodule Reference.GenerationTest do
  use ExUnit.Case, async: true
  @moduletag :consumer
  @moduletag :tmp_dir
  @root Path.expand("../fixtures", __DIR__)
  @sdk Path.expand("../../../native/rust/crates/guest/src/lib.rs", __DIR__)

  defp specs do
    for {language, name} <- [python: "Preview.Python", rust: "Preview.Rust"] do
      obs = Path.join(@root, "#{language}.json") |> File.read!() |> JSON.decode!()
      %{language: language, module: name, observation: obs}
    end
  end

  test "B1 preferred is small, full accounts for nested exports and docs survive compilation", %{tmp_dir: dir} do
    preferred = Path.join(dir, "preferred")
    full = Path.join(dir, "full")
    assert {:ok, _} = SnakeBridge.Build.libraries(specs(), preferred)
    assert {:ok, _} = SnakeBridge.Build.libraries(specs(), full, :full)
    for {mod, primary, nested} <- [{Preview.Python, {:describe, 3}, {:counter_add, 4}},
                                  {Preview.Rust, {:increment, 2}, {:nested_invert, 2}}] do
      for path <- [preferred, full] do
        file = Path.join([path, "lib", Macro.underscore(mod) <> ".ex"])
        [{^mod, beam}] = Code.compile_file(file)
        beam_file = Path.join(path, Atom.to_string(mod) <> ".beam")
        File.write!(beam_file, beam)
        assert {:docs_v1, _, _, _, %{"en" => _}, _, entries} = Code.fetch_docs(beam_file)
        visible = for {{:function, name, arity}, _, _, %{"en" => doc}, _} <- entries,
                      byte_size(doc) > 0, do: {name, arity}
        assert primary in visible
        assert (nested in visible) == (path == full)
        assert function_exported?(mod, elem(nested, 0), elem(nested, 1)) == (path == full)
        :code.delete(mod)
        :code.purge(mod)
      end
    end
  end

  test "B1 order-independent sources and no partial publication on collision", %{tmp_dir: dir} do
    [python, rust] = specs()
    reverse = update_in(python.observation["symbols"], &Enum.reverse/1)
    assert {:ok, first} = SnakeBridge.Build.libraries(specs(), Path.join(dir, "a"))
    assert {:ok, second} = SnakeBridge.Build.libraries([reverse, rust], Path.join(dir, "b"))
    assert first.files == second.files
    bad = Path.join(dir, "bad")
    assert {:error, _} = SnakeBridge.Build.libraries([python, python], bad)
    refute File.exists?(Path.join(bad, "inventory.json"))
  end

  @tag timeout: 120_000
  test "B1 compile and exercise the actual Rust output with its public SDK", %{tmp_dir: dir} do
    path = Path.join(dir, "release")
    assert {:ok, _} = SnakeBridge.Build.libraries(specs(), path, :full)
    [guest] = Path.wildcard(Path.join(path, "native/*.rs"))
    File.cp!(guest, Path.join(dir, "generated.rs"))
    libs = for {name, src} <- [{"snakebridge_guest", @sdk},
                              {"reference_guest", Path.join(@root, "reference_guest.rs")}] do
      out = Path.join(dir, "lib#{name}.rlib")
      run!("rustc", ["--edition=2021", "--crate-type=rlib", "--crate-name", name, src, "-o", out], dir)
      ["--extern", "#{name}=#{out}"]
    end
    File.cp!(Path.join(@root, "dispatch.rs"), Path.join(dir, "dispatch.rs"))
    bin = Path.join(dir, if(match?({:win32, _}, :os.type()), do: "dispatch.exe", else: "dispatch"))
    run!("rustc", ["--edition=2021", "--test", "dispatch.rs", "-o", bin] ++ List.flatten(libs), dir)
    run!(bin, [], dir)
  end

  defp run!(exe, args, dir) do
    {output, status} = System.cmd(exe, args, cd: dir, stderr_to_stdout: true)
    assert status == 0, output
  end
end
