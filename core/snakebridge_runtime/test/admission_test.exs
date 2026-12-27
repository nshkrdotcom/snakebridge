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
           ref: OperationRef.new("op", "interface")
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

  test "direct Rust and explicitly referenced lowering never invoke executor" do
    ctx = context()
    refute Map.has_key?(ctx.frontends, "snakebridge.rust/1")

    descriptor = %{
      abi: "snakebridge.rust/1",
      operation_id: "op",
      interface_id: "if",
      args: ["i64"],
      result: "i64"
    }

    assert %{status: :rejected, error: %{code: :unsupported_binding_abi}} =
             Runtime.invoke(ctx, descriptor, [1], %{})

    custom = context(frontends: %{"custom" => NativeLowerer})

    assert %{status: :rejected, error: %{code: :unsupported_binding_abi}} =
             Runtime.invoke(custom, %{abi: "custom"}, [], %{})

    refute_received {:invoked, _}
    assert %{status: :completed} = Runtime.generated(ctx, OperationRef.new("op", "if"), [1])
    assert_receive {:invoked, %{operation: %Snakepit.Core.Invocation{}}}
  end

  test "reviewed retain uses scope under default or ref policy and refuses strict copy" do
    ref = OperationRef.new("retain", "buffer")

    for policy <- [:copy, :ref] do
      ctx = context(scope: scope(), result_policy: policy)
      assert %{status: :completed} = Runtime.unary(ctx, ref, %Value.Bytes{data: "x"}, :retain)
      assert_receive {:invoked, %{scope: %Scope{owner_id: "owner"}}}
    end

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.unary(context(), ref, %Value.Bytes{data: "x"}, :retain)

    assert %{status: :rejected, error: %{code: :invalid_result_policy}} =
             Runtime.unary(
               context(scope: scope(), result_policy: :strict_copy),
               ref,
               %Value.Bytes{data: "x"},
               :retain
             )

    refute_received {:invoked, _}
  end

  test "invalid scope and excessive semantic values reject before the executor" do
    ctx = context()
    reference = OperationRef.new("retain", "buffer")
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
      kind: "buffer"
    }

    nested = %Value.Extension{namespace: "sample", name: "nested", value: [%{"key" => handle}]}

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.unary(ctx, reference, nested, :copy)

    assert %{status: :rejected, error: %{code: :stale_handle}} =
             Runtime.unary(%{ctx | scope: scope()}, reference, nested, :copy)

    assert %{status: :rejected} =
             Runtime.unary(%{ctx | scope: invalid}, reference, %Value.Bytes{data: "x"}, :retain)

    assert %{status: :rejected} =
             Runtime.unary(ctx, reference, String.duplicate("x", 1_048_577), :copy)

    refute_received {:invoked, _}
  end

  test "ref policy can be configured before scope but is checked at use" do
    ctx = context()
    assert {:ok, ref_ctx} = Context.with_result_policy(ctx, :ref)
    descriptor = %{abi: 2, kind: :call, module: "fixture", path: ["object"]}

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.invoke(ref_ctx, descriptor, [], %{})

    assert %{status: :rejected, error: %{code: :scope_required}} =
             Runtime.generated_python(ref_ctx, OperationRef.new("op", "if"), [], [])

    refute_received {:invoked, _}
  end

  test "text is validated without coercing opaque bytes or foreign handle shape" do
    bad = <<255>>

    definition = %{
      spec: %{"input" => "string", "output" => "string", "language" => "python", "name" => "copy"},
      ref: OperationRef.new("op", "if")
    }

    assert {:error, _} = SnakeBridge.Linked.lower(definition, bad, false)
    assert :error = SnakeBridge.Linked.validate_result(definition, bad)

    for value <- ["", "λ", String.duplicate("x", 1_048_576)] do
      assert {:ok, _} = SnakeBridge.Linked.lower(definition, value, false)
      assert :ok = SnakeBridge.Linked.validate_result(definition, value)
    end

    shared = %Snakepit.Core.Definition{
      ref: OperationRef.new("op", "if"),
      binding_id: "implementation",
      adapter: SnakeBridge.Authority,
      spec: %{
        shared: true,
        contract: %{input: :utf8, output: :utf8, effects: :none},
        native: %{
          abi: "snakebridge.rust/1",
          operation_id: "op",
          interface_id: "if",
          args: ["String"],
          result: "String"
        }
      }
    }

    assert {:error, %{code: :invalid_semantic_input}} =
             SnakeBridge.Authority.lower(shared, [bad], false)

    assert {:ok, _} = SnakeBridge.Authority.lower(shared, ["λ"], false)
    assert :error = SnakeBridge.Authority.validate_result(shared, bad)
    bytes = %{definition | spec: %{definition.spec | "input" => "bytes", "output" => "bytes"}}
    assert {:ok, _} = SnakeBridge.Linked.lower(bytes, %Value.Bytes{data: bad}, false)
    assert :error = SnakeBridge.Linked.validate_result(definition, %Value.Bytes{data: bad})
  end
end
