defmodule SnakeBridge.RuntimeTest do
  use ExUnit.Case, async: true

  alias SnakeBridge.{Context, Runtime}
  alias Snakepit.Core.{Outcome, Target, Trace}

  test "projection preserves refusal identity and quarantines malformed receipts" do
    result = Runtime.call(nil, nil, %{"value" => 0}, :copy)

    assert {:error, %SnakeBridge.Error{kind: :rejected, code: :invalid_context, request_id: id}} =
             SnakeBridge.Result.project(result)

    assert id == result.request_id

    assert {:error,
            %SnakeBridge.Error{kind: :uncertain, resource_safety: :quarantine, details: %{}}} =
             SnakeBridge.Result.project(Map.delete(result, :trace))
  end

  defmodule Direct do
    @behaviour Snakepit.Core.Executor

    def invoke(target, request, _opts) do
      {kind, id} = target.selector

      %Outcome{
        status: :completed,
        request_id: request.request_id,
        attempt_id: request.attempt_id,
        trace: request.trace,
        value: %{
          "target" => [to_string(kind), id],
          "namespace" => request.operation.namespace,
          "name" => request.operation.name,
          "payload" => request.operation.payload,
          "budget_ms" => request.budget_ms
        }
      }
    end
  end

  defp context(selector) do
    target = %Target{authority_id: "application", selector: selector, node: :local}
    trace = %Trace{trace_id: "trace-1", span_id: "span-1"}
    Context.new(target, executor: Direct, budget_ms: 1000, trace: trace)
  end

  test "target selection never changes the Python operation or supplied causality" do
    for selector <- [{:worker, "direct"}, {:pool, "cpu"}, {"custom", "remote"}] do
      assert {:ok, ctx} = context(selector)

      result =
        Runtime.invoke(ctx, %{abi: 2, kind: :call, module: "fixture", path: ["echo"]}, [nil], %{
          "timeout" => 4
        })

      assert %Outcome{status: :completed, trace: %Trace{trace_id: "trace-1"}} = result
      {kind, id} = selector
      assert result.value["target"] == [to_string(kind), id]
      assert result.value["budget_ms"] == 1000
      assert result.value["namespace"] == "snakebridge.python/2"
      assert result.value["name"] == "call"
      assert result.value["payload"]["args"] == [nil]
      assert result.value["payload"]["kwargs"] == SnakeBridge.Python.dict([["timeout", 4]])
      assert result.value["payload"]["path"] == ["echo"]
    end
  end

  test "omission and explicit None remain different requests" do
    assert {:ok, ctx} = context({:worker, "direct"})
    descriptor = %{abi: 2, kind: :call, module: "fixture", path: ["echo"]}
    one = Runtime.invoke(ctx, descriptor, [], %{})
    two = Runtime.invoke(ctx, descriptor, [nil], %{})
    assert one.value["payload"]["args"] == []
    assert two.value["payload"]["args"] == [nil]
    refute one.attempt_id == two.attempt_id
  end

  test "invalid contexts and argument containers fail without invoking an executor" do
    target = %Target{authority_id: "application", selector: {:worker, "one"}}
    assert {:error, _} = Context.new(target, [])

    assert {:error, %{code: :executor_unavailable}} =
             Context.new(target, executor: SnakeBridge.AbsentExecutor)

    assert {:error, %{code: :invalid_executor}} = Context.new(target, executor: Enum)

    assert {:error, %{code: :invalid_context}} =
             Context.new(target, executor: Direct, node: "other-owner")

    assert {:ok, ctx} = context({:worker, "direct"})

    assert %Outcome{status: :rejected} =
             Runtime.invoke(
               ctx,
               %{abi: 2, kind: :call, module: "fixture", path: ["echo"]},
               [],
               ctx
             )
  end
end
