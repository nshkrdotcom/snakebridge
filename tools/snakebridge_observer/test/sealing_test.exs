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

  defp handler_policy,
    do: %{
      "allowed_access_profiles" => ["contract_bound"],
      "capabilities" => %{"copied" => true, "serial" => true, "scoped_buffer" => true},
      "supported_limits" => %{
        "frame_bytes" => 8_388_608,
        "wire_nodes" => 131_072,
        "wire_depth" => 112,
        "metadata_field_bytes" => 1_048_576,
        "metadata_total_bytes" => 2_097_152,
        "value_nodes" => 10000,
        "value_bytes" => 1_048_576,
        "value_depth" => 32,
        "argument_slots" => 64,
        "payload_handles" => 64,
        "live_handles" => 32,
        "scopes" => 1,
        "release_batch_handles" => 32
      },
      "configured_hard_ms" => 86_400_000,
      "session_principal_policy_ref" => "foundation-fixture"
    }

  defp approved(root) do
    transport = Path.join(root, "transport.json")
    unless File.exists?(transport), do: File.write!(transport, "{}")

    %{
      plan_id: String.duplicate("a", 64),
      binding_abi: "snakebridge.owned/3",
      handler: handler_policy(),
      runtime_profile: nil,
      guest_transport: transport
    }
  end

  defp sha(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  test "runtime plan source commitments must match the actual final installation inventory" do
    hash = sha("approved adapter source")

    profile = %{
      "profile" => "trusted_dynamic",
      "binding_abi" => "snakebridge.python/2",
      "handler" => Map.put(handler_policy(), "allowed_access_profiles", ["trusted_dynamic"]),
      "installed_sources" => %{"approved_adapter.py" => hash}
    }

    assert :ok =
             Linked.verify_runtime_sources!(profile, %{
               "files" => %{"approved_adapter.py" => hash}
             })

    for inventory <- [
          %{},
          %{"approved_adapter.py" => sha("changed source")},
          %{"other_adapter.py" => hash}
        ] do
      assert_raise ArgumentError, fn ->
        Linked.verify_runtime_sources!(profile, %{"files" => inventory})
      end
    end
  end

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
          "parameters" => [
            %{
              "name" => "value",
              "type" => "string",
              "required" => true,
              "nullable" => false,
              "mode" => "copy",
              "kind" => "positional_only",
              "passing" => "positional"
            }
          ],
          "output" => "string",
          "source_sha256" => h,
          "binding_id" => h,
          "ref" => %{"interface_hash" => h, "operation_id" => h}
        }
      ])
    )

    Linked.seal("rust", exe, sha(bytes), wrapper, exports, approved(root))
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
    assert String.starts_with?(manifest, "{\"contracts\":")
    decoded = JSON.decode!(manifest)
    assert decoded["schema"] === 3

    assert decoded["contracts"] == %{
             "guest_message" => 4,
             "value_encoding" => "pg3/1",
             "handler_abi" => "snakepit.handler/2",
             "binding_abi" => "snakebridge.owned/3"
           }

    assert decoded["provenance"]["plan_schema"] == "snakebridge.surface/3"
  end

  test "changed executable or failed release publication cannot move the selected pin", %{
    tmp_dir: root
  } do
    {release, pin, exe, wrapper, exports} = target(root, "original")
    File.write!(exe, "changed")

    assert_raise ArgumentError, fn ->
      Linked.seal("rust", exe, sha("original"), wrapper, exports, approved(root))
    end

    assert File.read!(Path.join(release, "rust.pin")) == pin
    File.write!(exe, "original")
    File.write!(Path.join([release, pin, "wrapper.ex"]), "corrupt")

    assert_raise MatchError, fn ->
      Linked.seal("rust", exe, sha("original"), wrapper, exports, approved(root))
    end

    assert File.read!(Path.join(release, "rust.pin")) == pin
    assert Path.wildcard(Path.join(release, "*.stage-*")) == []
  end
end
