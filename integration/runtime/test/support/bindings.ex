defmodule SnakeBridge.RuntimeFixture.Bindings do
  @moduledoc false
  alias SnakeBridge.Compiler

  defp plan do
    kinds = [
      {"echo", "call", ["echo"]},
      {"block", "call", ["block_after_dispatch"]},
      {"sqrt", "call", ["sqrt"]}
    ]

    raw = %{
      "schema" => "snakebridge.observation/2",
      "symbols" =>
        Enum.map(kinds, fn {name, kind, path} ->
          %{
            "identity" => [if(name == "sqrt", do: "math", else: "snakebridge_fixture") | path],
            "route" => %{
              "module" => if(name == "sqrt", do: "math", else: "snakebridge_fixture"),
              "path" => path
            },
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
    plan
  end

  def table(token) do
    {:ok, %{guest: [table]}} = Compiler.Bindings.emit_python_plan(plan())
    path = Path.expand(token <> ".exports.json")
    File.write!(path, table.source)
    path
  end

  def compile do
    {:ok, [artifact]} = Compiler.emit(plan())
    Code.compile_string(artifact.source)
    :ok
  end
end

defmodule SnakeBridge.RuntimeFixture.DynamicCounter do
  @moduledoc "Explicit trusted-dynamic receiver scenario. No generated receiver support is claimed."
  def counter(ctx, args, kwargs),
    do:
      SnakeBridge.Runtime.invoke(
        ctx,
        %{abi: 2, kind: :construct, module: "snakebridge_fixture", path: ["Counter"]},
        args,
        kwargs
      )

  def add(ctx, handle, args, kwargs),
    do:
      SnakeBridge.Runtime.invoke(
        ctx,
        %{abi: 2, kind: :method, receiver: handle, path: ["add"]},
        args,
        kwargs
      )
end
