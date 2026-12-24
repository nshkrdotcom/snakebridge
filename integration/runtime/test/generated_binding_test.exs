defmodule SnakeBridge.GeneratedBindingTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.{Compiler, Context}
  alias Snakepit.Core.{Outcome, Target, Trace}

  defmodule EchoExecutor do
    @behaviour Snakepit.Core.Executor
    def invoke(target, request, _opts) do
      {kind, id} = target.selector
      %Snakepit.Core.Invocation{input: input} = request.operation

      receipt =
        Outcome.completed(request, %{"selector" => [to_string(kind), id], "payload" => input})

      %{receipt | result_validity: :valid}
    end
  end

  test "ordinary generated source compiles and uses the same runtime against every target selector" do
    raw = %{
      "schema" => "snakebridge.observation/2",
      "symbols" => [
        %{
          "identity" => ["fixture", "echo"],
          "route" => %{"module" => "fixture", "path" => ["echo"]},
          "kind" => "call",
          "provenance" => %{"source" => "recorded"},
          "signatures" => "unknown",
          "doc" => ~S|Literal """ and #{not_code}.|
        }
      ]
    }

    assert {:ok, symbols} = Compiler.normalize(raw)

    assert {:ok, plan} =
             Compiler.plan(symbols, [
               %{
                 module: "SnakeFixture.GeneratedFixture",
                 name: "echo",
                 identity: ["fixture", "echo"]
               }
             ])

    assert {:ok, [artifact]} = Compiler.emit(plan)
    [{module, _beam}] = Code.compile_string(artifact.source)

    on_exit(fn ->
      :code.purge(module)
      :code.delete(module)
    end)

    trace = %Trace{trace_id: "causality-test", span_id: "binding-call"}

    for selection <- [
          {:backend, "direct"},
          {:worker, "one"},
          {:pool, "cpu"},
          {"custom", "remote-service"}
        ] do
      target = %Target{authority_id: "app", selector: selection}

      assert {:ok, context} =
               Context.new(target, executor: EchoExecutor, budget_ms: 2000, trace: trace)

      outcome = apply(module, :echo_outcome, [context, [nil], %{"timeout" => 4}])

      assert %Outcome{
               status: :completed,
               trace: %Trace{trace_id: "causality-test", parent_span_id: "binding-call"},
               value: %{"payload" => payload}
             } = outcome

      {kind, id} = selection
      assert outcome.value["selector"] == [to_string(kind), id]
      assert payload["args"] == [nil]
      assert payload["kwargs"] == [["timeout", 4]]
    end
  end

  test "composition node override is explicit and an omitted override preserves target placement" do
    target = %Target{authority_id: "app", selector: {:worker, "one"}, node: "owner-a"}
    assert {:ok, original} = SnakeBridge.context(target, executor: EchoExecutor)
    assert original.target.node == "owner-a"

    assert {:ok, overridden} =
             SnakeBridge.context(target, executor: EchoExecutor, node: "owner-b")

    assert overridden.target.node == "owner-b"
    assert {:ok, local} = SnakeBridge.context(target, executor: EchoExecutor, node: :local)
    assert local.target.node == :local
  end
end
