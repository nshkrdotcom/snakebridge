defmodule SnakeBridge.CompilerContractTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Compiler

  test "generated files produce a real BEAM Docs chunk discoverable through Code.fetch_docs" do
    directory =
      Path.join(System.tmp_dir!(), "snakebridge-docs-#{System.unique_integer([:positive])}")

    File.mkdir_p!(directory)

    on_exit(fn ->
      :code.purge(SnakeFixture.DocumentedFixture)
      :code.delete(SnakeFixture.DocumentedFixture)
      File.rm_rf!(directory)
    end)

    documentation = ~S|A quote """ and literal #{never_evaluated}, with Unicode λ.|

    observations = %{
      "schema" => "snakebridge.observation/2",
      "symbols" => [
        %{
          "identity" => ["math", "sqrt"],
          "route" => %{"module" => "math", "path" => ["sqrt"]},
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
        %{module: "SnakeFixture.DocumentedFixture", name: "sqrt", identity: ["math", "sqrt"]}
      ])

    {:ok, [artifact]} = Compiler.emit(plan)
    source = Path.join(directory, "documented_fixture.ex")
    File.write!(source, artifact.source)

    {_, 0} = System.cmd("elixirc", ["-o", directory, source], stderr_to_stdout: true)

    {:module, SnakeFixture.DocumentedFixture} =
      :code.load_abs(
        Path.join(directory, "Elixir.SnakeFixture.DocumentedFixture")
        |> String.to_charlist()
      )

    assert {:docs_v1, _, _, _, _, _, entries} =
             Code.fetch_docs(Path.join(directory, "Elixir.SnakeFixture.DocumentedFixture.beam"))

    assert Enum.any?(entries, fn
             {{:function, :sqrt, 3}, _, _, %{"en" => text}, _} ->
               String.contains?(text, documentation)

             _ ->
               false
           end)

    actual =
      apply(SnakeFixture.DocumentedFixture, :__info__, [:functions])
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

    assert :ok = Compiler.verify_exports(plan, %{"SnakeFixture.DocumentedFixture" => actual})
  end

  test "node selection passes through the same generated binding and rejects unsupported owner placement" do
    target = Snakepit.worker("one", authority_id: "fixture")

    assert {:ok, context} =
             SnakeBridge.context(target, executor: Snakepit.Executor, node: "another-owner")

    assert context.target.node == "another-owner"
    outcome = apply(SnakeFixture.Generated, :echo_outcome, [context, [1], %{}])

    assert %Snakepit.Core.Outcome{status: :rejected, error: %{code: :unsupported_placement}} =
             outcome
  end
end
