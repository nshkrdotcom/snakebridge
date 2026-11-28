defmodule SnakeBridge.CompilerTest do
  use ExUnit.Case, async: true

  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.IR.{Parameter, Signature, Symbol}

  defp observation(name) do
    %Symbol{
      identity: ["fixture", name],
      provenance: %{source: "checked-in", revision: "v1"},
      signatures: [
        %Signature{
          provenance: %{source: "runtime"},
          parameters: [
            %Parameter{name: "value", extensions: %{"python" => {1, :positional}}},
            %Parameter{
              name: "optional",
              default: {:known, nil},
              extensions: %{"python" => {1, :positional}}
            }
          ]
        }
      ],
      extensions: %{"python" => {1, %{operation: :call}}},
      doc: ~S|Quotes """ and literal #{not_code}|
    }
  end

  test "selected inputs yield one deterministic export list and compilable literal docs" do
    selection = [{:echo, ["fixture", "echo"]}, {:repeat, ["fixture", "repeat"]}]
    observed = [observation("echo"), observation("repeat")]
    assert {:ok, plan} = Compiler.plan(observed, selection)
    assert {:ok, ^plan} = Compiler.plan(Enum.reverse(observed), Enum.reverse(selection))
    assert plan.exports == [{:echo, 3}, {:repeat, 3}]
    assert {:error, :invalid_output_module} = Compiler.emit(plan, nil)
    assert {:ok, source} = Compiler.emit(plan, SnakeBridge.GeneratedSample)
    assert [{SnakeBridge.GeneratedSample, beam}] = Code.compile_string(source)

    assert {:ok, {SnakeBridge.GeneratedSample, [{~c"Docs", docs_binary}]}} =
             :beam_lib.chunks(beam, [~c"Docs"])

    {:docs_v1, _, _, _, _, _, entries} = :erlang.binary_to_term(docs_binary)

    assert Enum.any?(entries, fn
             {{:function, :echo, 3}, _, _, %{"en" => doc}, _} -> doc == observation("echo").doc
             _ -> false
           end)

    exports = apply(SnakeBridge.GeneratedSample, :__info__, [:functions])

    assert Enum.reject(exports, fn {name, _} ->
             String.starts_with?(Atom.to_string(name), "__snakebridge")
           end) == plan.exports

    assert %Snakepit.Contract.Outcome{status: :rejected} =
             apply(SnakeBridge.GeneratedSample, :echo, [:invalid_context, [1], %{}])

    assert {:ok, expected} =
             SnakeBridge.Python.lower(:call, ["fixture", "echo"], [nil], %{"timeout" => 4})

    assert apply(SnakeBridge.GeneratedSample, :__snakebridge_operation__, [
             :echo,
             [nil],
             %{"timeout" => 4}
           ]) == {:ok, expected}

    assert expected.payload["args"] == [nil]
    assert expected.payload["kwargs"] == %{"timeout" => 4}
    assert {:ok, operation} = SnakeBridge.Python.lower(:call, ["fixture", "echo"], [], %{})
    assert operation.payload["args"] == []

    on_exit(fn ->
      :code.delete(SnakeBridge.GeneratedSample)
      :code.purge(SnakeBridge.GeneratedSample)
    end)
  end

  test "disjoint signatures and typed dialect extensions survive planning without fabricating arities" do
    symbol = observation("a")
    [first] = symbol.signatures
    scalar = {:opaque, ["fixture", "Object"]}
    result = {:record, [{"rows", {:sequence, {:map, :text, {:union, [:integer, :null]}}}}]}

    second = %Signature{
      parameters: [
        %Parameter{
          name: "transform",
          type: {:callable, [scalar], result},
          extensions: %{"python" => {1, :keyword_only}}
        }
      ],
      returns: {:extension, "python", 1, {:qualified, ["typing", "Never"]}},
      provenance: %{source: "stub", location: "fixture.pyi"}
    }

    observed = %{
      symbol
      | signatures: [first, second],
        resource: {:owned, :scope},
        effects: [:reads]
    }

    assert {:ok, plan} = Compiler.plan([observed], [{:a, observed.identity}])
    assert [%{symbol: ^observed}] = plan.bindings
    assert plan.exports == [{:a, 3}]

    invalid = %{
      observed
      | signatures: [%{second | returns: {:extension, "python", 2, {:qualified, ["a"]}}}]
    }

    assert {:error, {:unsupported_type_extension, "python", 2}} =
             Compiler.plan([invalid], [{:a, invalid.identity}])

    [p] = second.parameters
    impossible = %{p | default: :present_unknown, extensions: %{"python" => {1, :var_keyword}}}
    bad_shape = %{observed | signatures: [%{second | parameters: [impossible]}]}

    assert {:error, :invalid_python_parameter_shape} =
             Compiler.plan([bad_shape], [{:a, bad_shape.identity}])

    malformed = %{observed | signatures: [%{second | returns: {:imagined_type, 42}}]}
    assert {:error, :invalid_ir_type} = Compiler.plan([malformed], [{:a, malformed.identity}])
  end

  test "control structs cannot occupy the Python kwargs position" do
    control = %SnakeBridge.Context{server: self(), deadline_ms: 0}

    assert {:error, %Snakepit.Contract.Error{code: :invalid_python_operation}} =
             SnakeBridge.Python.lower(:call, ["builtins", "dict"], [], control)
  end

  test "unsupported Python extension versions fail before emission" do
    a = observation("a")
    symbol = %{a | extensions: %{"python" => {2, %{operation: :call, kinds: []}}}}
    assert {:error, {:unsupported_dialect, _}} = Compiler.plan([symbol], [{:a, a.identity}])
  end

  test "missing observations, duplicate aliases and unknown dialects are explicit errors" do
    a = observation("a")
    b = observation("b")

    assert {:error, {:missing_observation, ["fixture", "b"]}} =
             Compiler.plan([a], [{:a, b.identity}])

    assert {:error, {:duplicate_alias, :a}} =
             Compiler.plan([a, b], [{:a, a.identity}, {:a, b.identity}])

    unknown = %{a | extensions: %{"foreign" => {1, %{}}}}
    assert {:error, {:unsupported_dialect, _}} = Compiler.plan([unknown], [{:a, a.identity}])
    assert {:error, :publication_unavailable} = Compiler.publish(:unused, :unused)
  end
end
