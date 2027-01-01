defmodule SnakeBridge.AdmissionTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.{Context, Runtime}
  alias Snakepit.Core.{Operation, OperationRef, Outcome, Scope, Target, Value}

  defmodule Recorder do
    @behaviour Snakepit.Core.Executor
    def invoke(_, request, opts) do
      send(Keyword.fetch!(opts, :caller), {:invoked, request})
      Outcome.completed(request, nil)
    end

    def open_scope(_, _, _), do: raise("unused")
    def close_scope(_, _, _), do: raise("unused")
    def release(_, _, _, _), do: raise("unused")
  end

  defmodule NativeLowerer do
    def lower(_, _, _, _),
      do:
        {:ok,
         %Operation{
           namespace: "custom",
           name: "call",
           payload: nil,
           ref:
             OperationRef.new(
               "op",
               "ed33f8b12cf979bc58b40ac9c4f668ba2c447a5fd090646c12edc3b476764df5"
             )
         }, nil}

    def validate_result(_, _), do: :ok
  end

  defp context(opts \\ []) do
    target = %Target{authority_id: "authority", selector: {:worker, "worker"}}
    {:ok, ctx} = Context.new(target, [executor: Recorder] ++ opts)
    ctx
  end

  defp scope do
    %Scope{
      authority_id: "authority",
      authority_epoch: "epoch",
      domain_id: "worker",
      domain_epoch: "incarnation",
      owner_id: "owner",
      id: "scope"
    }
  end

  defp canonical(spec) do
    Map.update!(spec, "parameters", fn parameters ->
      Enum.map(parameters, fn parameter ->
        Map.merge(
          %{
            "nullable" => false,
            "mode" => "copy",
            "kind" => "positional_only",
            "passing" => "positional"
          },
          parameter
        )
      end)
    end)
  end

  test "direct Rust and explicitly referenced lowering never invoke executor" do
    ctx = context()
    refute Map.has_key?(ctx.frontends, "snakebridge.rust/1")

    descriptor = %{
      abi: "snakebridge.rust/1",
      operation_id: "op",
      interface_id: "587e4c15aa26b344725a50c600cd2d365a5b8ee8787f0412607ad391f1637212",
      args: ["i64"],
      result: "i64"
    }

    assert %{status: :rejected, error: %{code: :unsupported_binding_abi}} =
             Runtime.invoke(ctx, descriptor, [1], %{})

    custom = context(frontends: %{"custom" => NativeLowerer})

    assert %{status: :rejected, error: %{code: :unsupported_binding_abi}} =
             Runtime.invoke(custom, %{abi: "custom"}, [], %{})

    refute_received {:invoked, _}

    assert %{status: :completed} =
             Runtime.call(
               ctx,
               OperationRef.new(
                 "op",
                 "587e4c15aa26b344725a50c600cd2d365a5b8ee8787f0412607ad391f1637212"
               ),
               %{"arg0" => 1},
               :copy
             )

    assert_receive {:invoked, %{operation: %Snakepit.Core.Invocation{}}}
  end

  test "reviewed retain uses scope under default or ref policy and refuses strict copy" do
    ref =
      OperationRef.new(
        "retain",
        "c158187c49e0ce927fe0848651efa5954b781eec0acd9b66f605f7cc2a3c1bd9"
      )

    for policy <- [:copy, :ref] do
      ctx = context(scope: scope(), result_policy: policy)

      assert %{status: :completed} =
               Runtime.call(ctx, ref, %{"value" => %Value.Bytes{data: "x"}}, :handle)

      assert_receive {:invoked, %{scope: %Scope{owner_id: "owner"}}}
    end

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.call(context(), ref, %{"value" => %Value.Bytes{data: "x"}}, :handle)

    assert %{status: :rejected, error: %{code: :invalid_result_policy}} =
             Runtime.call(
               context(scope: scope(), result_policy: :strict_copy),
               ref,
               %{"value" => %Value.Bytes{data: "x"}},
               :handle
             )

    refute_received {:invoked, _}
  end

  test "invalid scope and excessive semantic values reject before the executor" do
    ctx = context()

    reference =
      OperationRef.new(
        "retain",
        "c158187c49e0ce927fe0848651efa5954b781eec0acd9b66f605f7cc2a3c1bd9"
      )

    invalid = %{scope() | generation: -1}

    handle = %Snakepit.Core.Handle{
      authority_id: "authority",
      authority_epoch: "epoch",
      domain_id: "worker",
      domain_epoch: "old",
      scope_id: "scope",
      scope_generation: 0,
      owner_id: "owner",
      id: "object",
      kind: "c158187c49e0ce927fe0848651efa5954b781eec0acd9b66f605f7cc2a3c1bd9"
    }

    nested = %Value.Extension{namespace: "sample", name: "nested", value: [%{"key" => handle}]}

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.call(ctx, reference, %{"value" => nested}, :copy)

    assert %{status: :rejected, error: %{code: :stale_handle}} =
             Runtime.call(%{ctx | scope: scope()}, reference, %{"value" => nested}, :copy)

    assert %{status: :rejected} =
             Runtime.call(
               %{ctx | scope: invalid},
               reference,
               %{"value" => %Value.Bytes{data: "x"}},
               :handle
             )

    assert %{status: :rejected} =
             Runtime.call(ctx, reference, %{"value" => String.duplicate("x", 1_048_577)}, :copy)

    refute_received {:invoked, _}
  end

  test "ref policy can be configured before scope but is checked at use" do
    ctx = context()
    assert {:ok, ref_ctx} = Context.with_result_policy(ctx, :ref)
    descriptor = %{abi: 2, kind: :call, module: "fixture", path: ["object"]}

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.invoke(ref_ctx, descriptor, [], %{})

    ref =
      OperationRef.new("op", "587e4c15aa26b344725a50c600cd2d365a5b8ee8787f0412607ad391f1637212")

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.call(ref_ctx, ref, {:python, [], []}, :dynamic)

    refute_received {:invoked, _}

    assert %{status: :completed} =
             Runtime.call(
               %{ref_ctx | scope: scope()},
               ref,
               {:python, [], [{"first", 1}, {"second", nil}]},
               :dynamic
             )

    assert_receive {:invoked,
                    %{
                      operation: %{
                        input: %{
                          "result_policy" => "ref",
                          "kwargs" => [["first", 1], ["second", nil]]
                        }
                      }
                    }}
  end

  test "text is validated without coercing opaque bytes or foreign handle shape" do
    bad = <<255>>

    definition = %{
      spec: %{
        "parameters" => [%{"name" => "value", "type" => "string", "required" => true}],
        "output" => "string",
        "language" => "python",
        "name" => "copy"
      },
      ref:
        OperationRef.new("op", "587e4c15aa26b344725a50c600cd2d365a5b8ee8787f0412607ad391f1637212")
    }

    definition = Map.update!(definition, :spec, &canonical/1)
    assert {:error, _} = SnakeBridge.Linked.lower(definition, %{"value" => bad}, false)
    assert :error = SnakeBridge.Linked.validate_result(definition, bad)

    for value <- ["", "λ", String.duplicate("x", 1_048_571)] do
      assert {:ok, _} = SnakeBridge.Linked.lower(definition, %{"value" => value}, false)
      assert :ok = SnakeBridge.Linked.validate_result(definition, value)
    end

    shared = %Snakepit.Core.Definition{
      ref:
        OperationRef.new("op", "587e4c15aa26b344725a50c600cd2d365a5b8ee8787f0412607ad391f1637212"),
      binding_id: "implementation",
      adapter: SnakeBridge.Authority,
      spec: %{
        shared: true,
        contract: %{input: :utf8, output: :utf8, effects: :none},
        native: %{
          abi: "snakebridge.rust/1",
          operation_id: "op",
          interface_id: "587e4c15aa26b344725a50c600cd2d365a5b8ee8787f0412607ad391f1637212",
          args: ["String"],
          result: "String"
        }
      }
    }

    assert {:error, %{code: :invalid_semantic_input}} =
             SnakeBridge.Authority.lower(shared, %{"arg0" => bad}, false)

    assert {:ok, _} = SnakeBridge.Authority.lower(shared, %{"arg0" => "λ"}, false)
    assert :error = SnakeBridge.Authority.validate_result(shared, bad)

    bytes = %{
      definition
      | spec: %{
          definition.spec
          | "parameters" => [%{"name" => "value", "required" => true, "type" => "bytes"}],
            "output" => "bytes"
        }
    }

    bytes = Map.update!(bytes, :spec, &canonical/1)

    assert {:ok, _} =
             SnakeBridge.Linked.lower(bytes, %{"value" => %Value.Bytes{data: bad}}, false)

    assert :error = SnakeBridge.Linked.validate_result(definition, %Value.Bytes{data: bad})
  end

  test "linked profile validates multi-handle, consumes, and closed structured types" do
    h1 = %Snakepit.Core.Handle{
      authority_id: "a",
      authority_epoch: "11111111111111111111111111111111",
      domain_id: "w",
      domain_epoch: "22222222222222222222222222222222",
      scope_id: "33333333333333333333333333333333",
      scope_generation: 0,
      owner_id: "o",
      id: "44444444444444444444444444444444",
      kind: "gz_encoder"
    }

    h2 = %{h1 | id: "55555555555555555555555555555555", kind: "compression"}

    spec = %{
      "language" => "rust",
      "name" => "combine",
      "call_kind" => "method",
      "parameters" => [
        %{
          "name" => "self",
          "type" => %{"handle" => "gz_encoder"},
          "required" => true,
          "mode" => "consume"
        },
        %{
          "name" => "level",
          "type" => %{"handle" => "compression"},
          "required" => true,
          "mode" => "borrow"
        },
        %{"name" => "flags", "type" => %{"flags" => 0b1011}, "required" => true},
        %{
          "name" => "meta",
          "type" => %{
            "record" => [
              %{
                "name" => "tag",
                "type" => %{"enum" => %{"repr" => "string", "values" => ["fast", "best"]}},
                "required" => true
              },
              %{"name" => "note", "type" => %{"option" => "string"}, "required" => false}
            ]
          },
          "required" => true
        }
      ],
      "output" => %{"handle" => "gz_encoder"}
    }

    defn = %{
      spec: canonical(spec),
      ref:
        OperationRef.new("op", "587e4c15aa26b344725a50c600cd2d365a5b8ee8787f0412607ad391f1637212")
    }

    assert SnakeBridge.Linked.returns_handle?(spec["output"])
    assert SnakeBridge.Linked.handle_slots(spec["parameters"], "consume") == ["self"]

    valid_slots = %{"self" => h1, "level" => h2, "flags" => 0b1001, "meta" => %{"tag" => "fast"}}
    assert {:ok, _} = SnakeBridge.Linked.lower(defn, valid_slots, true)
    assert {:error, _} = SnakeBridge.Linked.lower(defn, valid_slots, false)
    assert {:error, _} = SnakeBridge.Linked.lower(defn, %{valid_slots | "flags" => 0b0100}, true)

    assert {:error, _} =
             SnakeBridge.Linked.lower(defn, %{valid_slots | "meta" => %{"tag" => "bad"}}, true)

    assert :ok = SnakeBridge.Linked.validate_result(defn, h1)
    assert :error = SnakeBridge.Linked.validate_result(defn, h2)
  end

  test "dynamic wire primitive validates bounded copyable values including nested bytes" do
    alias Snakepit.Core.Value.Bytes

    spec = %{
      "language" => "python",
      "name" => "echo_dyn",
      "parameters" => [%{"name" => "x", "type" => "dynamic", "required" => true}],
      "output" => "dynamic"
    }

    defn = %{
      spec: canonical(spec),
      ref:
        OperationRef.new(
          "op_dyn",
          "5c47662bc68e81a7e6496b0f090ee97a6d2f3f266a72fafae6d9736495063e09"
        )
    }

    for ok_val <- [
          nil,
          true,
          -42,
          3.14,
          "hello",
          %Bytes{data: <<0, 1, 255>>},
          [1, "a", %Bytes{data: "raw"}, %{"k" => [nil, true, %Bytes{data: <<9>>}]}]
        ] do
      assert {:ok, _} = SnakeBridge.Linked.lower(defn, %{"x" => ok_val}, false)
      assert :ok = SnakeBridge.Linked.validate_result(defn, ok_val)
    end

    for bad_val <- [
          List.duplicate(nil, 10_000),
          %{"x" => %Bytes{data: :binary.copy("x", 1_048_576)}},
          [true, 1, :binary.copy("a", 1_048_568)],
          [{1, 2}],
          :atom_not_allowed,
          self(),
          %{1 => "non_string_key"},
          <<255, 254>>,
          9_223_372_036_854_775_808
        ] do
      assert {:error, _} = SnakeBridge.Linked.lower(defn, %{"x" => bad_val}, false)
      assert :error = SnakeBridge.Linked.validate_result(defn, bad_val)
    end
  end
end
