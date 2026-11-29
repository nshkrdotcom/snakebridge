defmodule SnakeBridge.CompilerContractTest do
  use ExUnit.Case, async: false
  alias SnakeBridge.Compiler

  test "generated files produce a real BEAM Docs chunk discoverable through Code.fetch_docs" do
    directory =
      Path.join(System.tmp_dir!(), "snakebridge-docs-#{System.unique_integer([:positive])}")

    File.mkdir_p!(directory)
    old_options = Code.compiler_options(docs: true)

    on_exit(fn ->
      Code.compiler_options(old_options)
      Code.delete_path(directory)
      :code.purge(SnakeBridge.DocumentedFixture)
      :code.delete(SnakeBridge.DocumentedFixture)
      File.rm_rf!(directory)
    end)

    documentation = ~S|A quote """ and literal #{never_evaluated}, with Unicode λ.|

    observations = %{
      "schema" => "snakebridge.observation/1",
      "symbols" => [
        %{
          "identity" => ["math", "sqrt"],
          "kind" => "call",
          "provenance" => %{"source" => "checked-in"},
          "signatures" => "unknown",
          "doc" => documentation
        }
      ]
    }

    {:ok, symbols} = Compiler.normalize(observations)

    {:ok, plan} =
      Compiler.plan(symbols, [
        %{module: "SnakeBridge.DocumentedFixture", name: "sqrt", identity: ["math", "sqrt"]}
      ])

    {:ok, [artifact]} = Compiler.emit(plan)
    source = Path.join(directory, "documented_fixture.ex")
    File.write!(source, artifact.source)

    assert {:ok, [SnakeBridge.DocumentedFixture], _warnings} =
             Kernel.ParallelCompiler.compile_to_path([source], directory)

    Code.prepend_path(directory)
    assert {:docs_v1, _, _, _, _, _, entries} = Code.fetch_docs(SnakeBridge.DocumentedFixture)

    assert Enum.any?(entries, fn
             {{:function, :sqrt, 3}, _, _, %{"en" => text}, _} -> text == documentation
             _ -> false
           end)

    actual =
      apply(SnakeBridge.DocumentedFixture, :__info__, [:functions])
      |> Enum.reject(fn {name, _} -> name == :__snakebridge_exports__ end)
      |> Enum.map(fn {name, arity} -> {Atom.to_string(name), arity} end)

    assert :ok = Compiler.verify_exports(plan, %{"SnakeBridge.DocumentedFixture" => actual})
  end

  test "node selection passes through the same generated binding and rejects unsupported owner placement" do
    SnakeBridge.RuntimeFixture.Bindings.compile()
    target = Snakepit.worker("one", authority_id: "fixture")
    assert {:ok, context} = SnakeBridge.context(target, node: "another-owner")
    assert context.target.node == "another-owner"
    outcome = apply(SnakeBridge.RuntimeFixture.Generated, :echo, [context, [1], %{}])

    assert %Snakepit.Core.Outcome{status: :rejected, error: %{code: :unsupported_placement}} =
             outcome
  end
end
