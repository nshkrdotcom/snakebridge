defmodule SnakeBridge.Compiler.Identity do
  @moduledoc """
  An operation names one foreign route. Its interface describes the callable
  semantics. Neither identity depends on Elixir spelling or the set of siblings.
  Guests consume opaque IDs emitted here and never reconstruct ETF.
  """
  def python(symbol) do
    shapes = case symbol.signatures do
      :unknown -> :bounded_dynamic
      variants -> Enum.map(variants, &Map.take(&1, [:parameters, :returns]))
    end
    pair(:python, symbol.identity, symbol.kind, "snakebridge.python/2",
         {shapes, symbol.resource, symbol.effects, symbol.activity})
  end

  def rust(row), do: pair(:rust, row.path, :call, "snakebridge.rust/1",
                           {:owned, row.args, row.result})

  defp pair(language, route, kind, abi, shape) do
    operation = digest({"snakebridge.operation/1", language, route, kind})
    interface = digest({"snakebridge.interface/1", operation, abi, shape, :unary, :no_rollback, :outcome})
    %{operation_id: operation, interface_id: interface}
  end

  def digest(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
