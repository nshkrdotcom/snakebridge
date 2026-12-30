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
                "rustc_flags_sha256" => "default",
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
    same = mk_source.("1.0.0", ["default"], "machine-local", "i64")
    assert plan_for.(same).binding_id == v1.binding_id

    config =
      update_in(
        same,
        ["items", Access.at(0), "rust_identity", "build_config", "rustc_flags_sha256"],
        fn _ -> "cfg2" end
      )

    refute plan_for.(config).binding_id == v1.binding_id
    renamed = Map.put(same, "namespace", "new_route")
    refute plan_for.(renamed).operation_id == v1.operation_id

    other =
      put_in(same, ["items", Access.at(0), "rust_identity", "defining_item", "canonical_path"], [
        "another"
      ])

    refute plan_for.(other).binding_id == v1.binding_id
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

  test "Phase 3 general Rust lowering emits typed ResourceSlot, borrow_mut, consume, trait methods, and excludes borrowed returns" do
    digest = String.duplicate("a", 64)

    items = [
      %{
        "owner" => true,
        "owner_name" => "GzEncoder",
        "owner_canon" => ["flate2", "write", "GzEncoder"],
        "owner_generics" => ["W"],
        "parameterized_owner" => true,
        "name" => "new",
        "declared_in" => ["flate2", "write", "GzEncoder"],
        "declared_name" => "new",
        "args" => [%{"binder" => "owner", "index" => 0}],
        "result" => "flate2::write::GzEncoder<W>",
        "generic" => false,
        "generics" => [],
        "receiver" => nil,
        "restricted" => false,
        "conditions" => [],
        "loss_reasons" => [],
        "doc" => "Construct encoder"
      },
      %{
        "owner" => true,
        "owner_name" => "GzEncoder",
        "owner_canon" => ["flate2", "write", "GzEncoder"],
        "owner_generics" => ["W"],
        "impl_trait" => "std::io::Write",
        "parameterized_owner" => true,
        "name" => "write_all",
        "declared_in" => ["flate2", "write", "GzEncoder"],
        "declared_name" => "write_all",
        "args" => ["self", "&[u8]"],
        "result" => "Result<(),Error>",
        "generic" => false,
        "generics" => [],
        "receiver" => %{"kind" => "borrow_mut"},
        "restricted" => false,
        "conditions" => [],
        "loss_reasons" => [],
        "doc" => "Write bytes"
      },
      %{
        "owner" => true,
        "owner_name" => "GzEncoder",
        "owner_canon" => ["flate2", "write", "GzEncoder"],
        "owner_generics" => ["W"],
        "parameterized_owner" => true,
        "name" => "finish",
        "declared_in" => ["flate2", "write", "GzEncoder"],
        "declared_name" => "finish",
        "args" => ["self"],
        "result" => "Result<W,Error>",
        "generic" => false,
        "generics" => [],
        "receiver" => %{"kind" => "consume"},
        "restricted" => false,
        "conditions" => [],
        "loss_reasons" => [],
        "doc" => "Finish stream"
      },
      %{
        "owner" => true,
        "owner_name" => "Regex",
        "owner_canon" => ["regex", "Regex"],
        "owner_generics" => [],
        "parameterized_owner" => false,
        "name" => "find",
        "declared_in" => ["regex", "Regex"],
        "declared_name" => "find",
        "args" => ["self", "&str"],
        "result" => "Option<Match>",
        "generic" => false,
        "generics" => [],
        "receiver" => %{"kind" => "borrow"},
        "restricted" => false,
        "conditions" => [],
        "loss_reasons" => [
          %{"reason" => "borrowed_return_lifetime", "detail" => "borrows haystack"}
        ],
        "doc" => "Borrowed return excluded"
      }
    ]

    mod = %{
      "namespace" => "flate2",
      "source_sha256" => digest,
      "items" => items,
      "resolution" => %{"crate" => "flate2"},
      "sources" => %{},
      "module_conditions" => %{}
    }

    policy = %{
      resources: %{
        "GzEncoder" => %{
          "kind" => "gz_encoder",
          "rust_type" => "flate2::write::GzEncoder<Vec<u8>>"
        },
        "Regex" => %{"kind" => "regex", "rust_type" => "regex::Regex"}
      }
    }

    spec = LinkedFrontend.library(:rust, "GeneralRust", [mod], policy)
    {:ok, plan} = Surface.plan([spec], :preferred)
    review = Surface.review(plan)
    entries = hd(review.libraries).entries

    find_entry = Enum.find(entries, &(&1.route == "flate2::Regex::find"))
    assert find_entry.status == "unsupported"
    assert find_entry.reason == "borrowed_return_lifetime"

    {:ok, [%{guest: [exports_file, main_rs]}]} = Surface.emit(plan)
    exports = JSON.decode!(exports_file.source)

    assert Enum.map(exports, & &1["name"]) == [
             "gz_encoder_finish",
             "gz_encoder_new",
             "gz_encoder_write_all"
           ]

    assert main_rs.source =~ "enum ResourceSlot"
    assert main_rs.source =~ "GzEncoder(flate2::write::GzEncoder<Vec<u8>>)"
    assert main_rs.source =~ "ctx.borrow_mut"
    assert main_rs.source =~ "std::io::Write::write_all"
    assert main_rs.source =~ "ctx.take"
    assert main_rs.source =~ "ctx.check_args"
    # Fail before emitting two simultaneous borrows of a mutable resource table.
    mixed = %{Enum.at(items, 1) | "args" => ["self", "&flate2::write::GzEncoder<Vec<u8>>"]}
    bad = LinkedFrontend.library(:rust, "BadBorrows", [%{mod | "items" => [mixed]}], policy)

    assert {:ok, [%{projection: nil, reason: "unsupported_simultaneous_rust_borrows"}]} =
             LinkedFrontend.inventory(bad.observation, %{})

    assert {:ok, [{%{"list" => %{"option" => "i64"}}, nil}], "i64",
            %{arg_codecs: [vec: {:option, {:copy, "i64"}}]}} =
             SnakeBridge.Compiler.Static.direct_types(["Vec<Option<i64>>"], "i64")

    assert {:ok, [], %{"option" => %{"list" => "boolean"}},
            %{result_codec: {:option, {:vec, :copy}}}} =
             SnakeBridge.Compiler.Static.direct_types([], "Option<Vec<bool>>")

    assert main_rs.source =~ "ctx.retain(ResourceSlot::GzEncoder"
  end
end
