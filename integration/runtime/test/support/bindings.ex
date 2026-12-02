defmodule SnakeBridge.RuntimeFixture.Bindings do
  @moduledoc false
  alias SnakeBridge.Compiler

  def compile do
    kinds = [
      {"echo", "call", ["echo"]},
      {"counter", "construct", ["Counter"]},
      {"add", "method", ["Counter", "add"]},
      {"block", "call", ["block_after_dispatch"]},
      {"sqrt", "call", ["sqrt"]}
    ]

    raw = %{
      "schema" => "snakebridge.observation/1",
      "symbols" =>
        Enum.map(kinds, fn {name, kind, path} ->
          %{
            "identity" => [if(name == "sqrt", do: "math", else: "snakebridge_fixture") | path],
            "kind" => kind,
            "provenance" => %{"source" => "checked-in-fixture"},
            "signatures" => "unknown"
          }
        end)
    }

    selections =
      Enum.map(kinds, fn {name, _, path} ->
        %{
          module: "SnakeFixture.Generated",
          name: name,
          identity: [if(name == "sqrt", do: "math", else: "snakebridge_fixture") | path]
        }
      end)

    {:ok, symbols} = Compiler.normalize(raw)
    {:ok, plan} = Compiler.plan(symbols, selections)
    {:ok, [artifact]} = Compiler.emit(plan)
    # Profile modules run serially but may share one Mix test VM. Remove the
    # prior test-only definition before recompiling this exact emitted source.
    :code.purge(SnakeFixture.Generated)
    :code.delete(SnakeFixture.Generated)
    Code.compile_string(artifact.source)
    :ok
  end
end
