defmodule SnakeBridge.SealingTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Observer.Linked

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "sb-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      )

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{tmp_dir: dir}
  end

  defp sha(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  defp target(root, bytes) do
    File.mkdir_p!(root)
    exe = Path.join(root, "guest")
    wrapper = Path.join(root, "wrapper.ex")
    exports = Path.join(root, "exports.json")
    File.write!(exe, bytes)
    File.write!(wrapper, "defmodule Reviewed do\nend\n")
    h = String.duplicate("a", 64)

    File.write!(
      exports,
      JSON.encode!([
        %{
          "name" => "echo",
          "language" => "rust",
          "library" => "fixture",
          "symbol" => "echo",
          "keywords" => [],
          "parameters" => [%{"name" => "value", "type" => "string", "required" => true}],
          "output" => "string",
          "source_sha256" => h,
          "binding_id" => h,
          "ref" => %{"interface_id" => h, "operation_id" => h}
        }
      ])
    )

    Linked.seal("rust", exe, sha(bytes), wrapper, exports)
    release = Path.join(root, "releases")
    pin = File.read!(Path.join(release, "rust.pin"))
    {release, pin, exe, wrapper, exports}
  end

  test "equivalent installation roots have one portable pin and distinct bindings", %{
    tmp_dir: root
  } do
    {a, pin, _, _, _} = target(Path.join(root, "first"), "same executable bytes")
    {b, ^pin, _, _, _} = target(Path.join(root, "second"), "same executable bytes")
    manifest = File.read!(Path.join([a, pin, "manifest.json"]))
    assert manifest == File.read!(Path.join([b, pin, "manifest.json"]))
    assert sha(manifest) == pin
    refute manifest =~ root
    assert Enum.sort(File.ls!(Path.join(a, pin))) == ~w(exports.json manifest.json wrapper.ex)
    one = File.read!(Path.join([a, "bindings", pin <> ".json"])) |> JSON.decode!()
    two = File.read!(Path.join([b, "bindings", pin <> ".json"])) |> JSON.decode!()
    assert one["manifest_sha256"] == two["manifest_sha256"]
    refute one["launcher"] == two["launcher"]
    assert one["pyvenv_cfg"] == nil
    assert String.starts_with?(manifest, "{\"environment\":{},\"executable_sha256\":")
    decoded = JSON.decode!(manifest)
    assert decoded["schema"] === 2
    assert decoded["protocol"] == "pg3"
  end

  test "changed executable or failed release publication cannot move the selected pin", %{
    tmp_dir: root
  } do
    {release, pin, exe, wrapper, exports} = target(root, "original")
    File.write!(exe, "changed")

    assert_raise ArgumentError, fn ->
      Linked.seal("rust", exe, sha("original"), wrapper, exports)
    end

    assert File.read!(Path.join(release, "rust.pin")) == pin
    File.write!(exe, "original")
    File.write!(Path.join([release, pin, "wrapper.ex"]), "corrupt")
    assert_raise MatchError, fn -> Linked.seal("rust", exe, sha("original"), wrapper, exports) end
    assert File.read!(Path.join(release, "rust.pin")) == pin
    assert Path.wildcard(Path.join(release, "*.stage-*")) == []
  end
end
