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

  test "compiled generated API preserves documentation, exports and explicit target selection" do
    documentation = ~S|A quote """ and literal #{never_evaluated}, with Unicode λ.|

    raw = %{
      "schema" => "snakebridge.observation/2",
      "symbols" => [
        %{
          "identity" => ["fixture", "echo"],
          "route" => %{"module" => "fixture", "path" => ["echo"]},
          "kind" => "call",
          "provenance" => %{"source" => "recorded"},
          "signatures" => "unknown",
          "doc" => documentation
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
    [{module, beam}] = Code.compile_string(artifact.source)

    directory =
      Path.join(
        System.tmp_dir!(),
        "snakebridge-docs-" <> Base.encode16(:crypto.strong_rand_bytes(8))
      )

    on_exit(fn ->
      :code.delete(module)
      :code.purge(module)
      File.rm_rf!(directory)
    end)

    File.mkdir!(directory)
    beam_file = Path.join(directory, Atom.to_string(module) <> ".beam")
    File.write!(beam_file, beam)

    assert {:docs_v1, _, _, _, _, _, entries} = Code.fetch_docs(beam_file)

    assert Enum.any?(entries, fn
             {{:function, :echo, 3}, _, _, %{"en" => text}, _} ->
               String.contains?(text, documentation)

             _ ->
               false
           end)

    actual =
      module.__info__(:functions)
      |> Enum.reject(fn {name, _} ->
        name in [
          :__snakebridge_definitions__,
          :__snakebridge_bindings__,
          :__snakebridge_interfaces__,
          :__snakebridge_exports__,
          :__snakebridge_abi__,
          :__snakebridge_generation__
        ]
      end)
      |> Enum.map(fn {name, arity} -> {Atom.to_string(name), arity} end)

    assert :ok = Compiler.verify_exports(plan, %{artifact.module => actual})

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

    target = Snakepit.worker("one", authority_id: "fixture")

    assert {:ok, context} =
             SnakeBridge.context(target, executor: Snakepit.Executor, node: "another-owner")

    assert context.target.node == "another-owner"

    assert %Outcome{status: :rejected, error: %{code: :unsupported_placement}} =
             apply(module, :echo_outcome, [context, [1], %{}])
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
