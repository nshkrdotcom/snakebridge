defmodule SnakeBridge.UnifiedIRTest do
  use ExUnit.Case, async: true

  alias SnakeBridge.Compiler.{
    DiscoveryIR,
    LinkedFrontend,
    LoweringPlan,
    Schema,
    SemanticIR,
    Surface
  }

  test "Schema v2 validates nominal TypeDef registries, enums, flags, maps, tuples and rejects cycles" do
    types = %{
      "Color" => {:enum, :utf8, [{"red", "red"}, {"blue", "blue"}]},
      "Perms" => {:flags, :u64, [{"read", 1}, {"write", 2}]},
      "Point" => {:record, [{"x", :required, :i32}, {"y", :required, :i32}]},
      "RegexHandle" =>
        {:resource,
         %{lifetime: :scope, affinity: :serial, mutability: :immutable, finalizer: :drop}},
      "MatchInfo" =>
        {:record,
         [
           {"color", :required, {:ref, "Color"}},
           {"perms", :omittable, {:ref, "Perms"}},
           {"origin", :required, {:ref, "Point"}}
         ]}
    }

    assert Schema.valid_type?({:ref, "MatchInfo"}, types)
    assert Schema.valid_type?({:map, :utf8, {:tuple, [:i64, {:ref, "Point"}]}}, types)
    assert Schema.valid_return_type?({:resource, "RegexHandle", :scope, :owned}, types)

    # WIT return-position invariant: borrowed handles cannot escape in any return position
    refute Schema.valid_return_type?({:resource, "RegexHandle", :scope, :borrow}, types)
    refute Schema.valid_return_type?({:resource, "RegexHandle", :scope, :borrow_mut}, types)

    refute Schema.valid_return_type?(
             {:option, {:resource, "RegexHandle", :scope, :borrow}},
             types
           )

    refute Schema.valid_return_type?(
             {:record, "Leak", [{"h", :required, {:resource, "RegexHandle", :scope, :borrow}}]},
             types
           )

    # Cyclic nominal refs are rejected
    cyclic = %{
      "A" => {:record, [{"b", :required, {:ref, "B"}}]},
      "B" => {:record, [{"a", :required, {:ref, "A"}}]}
    }

    refute Schema.valid_type?({:ref, "A"}, cyclic)
  end

  test "SemanticIR.declared rejects borrowed resources in return position and accepts owned resources" do
    types = %{
      "Regex" =>
        {:resource,
         %{lifetime: :scope, affinity: :serial, mutability: :immutable, finalizer: :drop}}
    }

    owned_sig = %{
      types: types,
      parameters: [{"pattern", :required, :utf8}],
      receiver: nil,
      result: {:result, {:resource, "Regex", :scope, :owned}, :utf8},
      activity: :unary,
      effects: :none,
      errors: :outcome,
      cancellation: :no_rollback
    }

    assert {:ok, %SemanticIR{} = ir} =
             SemanticIR.declared(:rust, owned_sig, %{
               origin: "regex",
               item: "Regex::new",
               reviewed: owned_sig
             })

    assert %{schema: "snakebridge.schema/2", eligibility: "declared"} = SemanticIR.review(ir)

    borrowed_sig = %{owned_sig | result: {:resource, "Regex", :scope, :borrow}}

    assert {:error, :unsupported_schema} =
             SemanticIR.declared(:rust, borrowed_sig, %{
               origin: "regex",
               item: "Regex::borrow_leak",
               reviewed: borrowed_sig
             })
  end

  test "5-layer Rust identity in DiscoveryIR distinguishes multi-version crates and feature toggles" do
    mk_source = fn version, features, rmeta, result ->
      %{
        "namespace" => "multiversion_probe",
        "resolution" => %{},
        "source_sha256" => String.duplicate("b", 64),
        "items" => [
          %{
            "owner" => nil,
            "name" => "shared_fn",
            "args" => ["i64"],
            "generic" => false,
            "restricted" => false,
            "result" => result,
            "rust_identity" => %{
              "package_origin" => %{
                "package_id" => "path+file:///dup_local_v#{version}#dup_local@#{version}",
                "source" => "path",
                "name" => "dup_local",
                "version" => version
              },
              "defining_item" => %{
                "target_kind" => "lib",
                "target_name" => "dup_local",
                "canonical_path" => ["dup_local", "shared_fn"],
                "kind" => "function",
                "impl_owner" => nil,
                "impl_trait" => nil
              },
              "build_config" => %{
                "target_triple" => "x86_64-unknown-linux-gnu",
                "features" => features,
                "cfg_hash" => "default",
                "rustc_version" => "1.98.0"
              },
              "rmeta_hash" => rmeta
            }
          }
        ]
      }
    end

    plan_for = fn src ->
      lib = LinkedFrontend.library(:rust, "Reviewed.Multi", [src], %{})
      assert {:ok, plan} = Surface.plan([lib])
      [entry] = hd(plan.libraries).entries
      entry.operation
    end

    v1 = plan_for.(mk_source.("1.0.0", ["default"], "464ea7cd09b5eca7", "i64"))
    v2 = plan_for.(mk_source.("2.0.0", ["default"], "dcc80920c0998272", "i64"))
    v1_feat = plan_for.(mk_source.("1.0.0", ["default", "extra_v1"], "96163bbdc614a9da", "i64"))

    # Public route & semantic signature are identical, so operation_id & interface_id stay stable,
    # while binding_id changes cleanly across package version AND feature toggles!
    assert v1.operation_id == v2.operation_id
    assert v1.interface_id == v2.interface_id
    refute v1.binding_id == v2.binding_id
    refute v1.binding_id == v1_feat.binding_id
  end

  test "DiscoveryIR preserves CaptureLoss diagnostics and LoweringPlan canonicalizes cleanly" do
    item =
      DiscoveryIR.from_rust_item("regex::Regex::find", %{
        "name" => "find",
        "owner_name" => "Regex",
        "result" => "Option<Match<'h>>",
        "eligibility" => "unsupported",
        "loss_reasons" => [
          %{"reason" => "borrowed_return_lifetime", "detail" => "Match<'h> borrows &'h str"}
        ]
      })

    assert item.eligibility == :unsupported
    assert [%DiscoveryIR.CaptureLoss{reason: "borrowed_return_lifetime"}] = item.loss_reasons

    plan = %LoweringPlan{abi: "owned/2", adapter: :direct, args: ["&str"], result: "bool"}
    canonical = LoweringPlan.to_canonical_map(plan)
    assert is_map(canonical) and not is_struct(canonical)

    assert canonical == %{
             abi: "owned/2",
             adapter: :direct,
             args: ["&str"],
             result: "bool",
             keywords: [],
             receiver: false
           }
  end
end
