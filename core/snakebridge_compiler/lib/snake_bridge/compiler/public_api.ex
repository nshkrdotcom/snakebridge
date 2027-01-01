defmodule SnakeBridge.Compiler.PublicAPI do
  @moduledoc """
  Public spelling and argument convention are reviewed separately from source
  discovery. A supplied surface is exhaustive for the chosen selection.
  """
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.Identity

  def apply_to(rows, nil, _), do: {:ok, rows}

  def apply_to(rows, api, routes) when is_list(api) do
    indexed = Map.new(api, &{&1["route"], &1})

    with true <- length(api) == map_size(indexed),
         true <- Enum.all?(api, &(is_map(&1) and Compiler.name?(&1["name"]))),
         true <- Enum.all?(Map.keys(indexed), &MapSet.member?(routes, &1)) do
      Compiler.Observation.collect(rows, fn row -> pin(row, indexed[row.route]) end)
    else
      _ -> {:error, :invalid_public_api}
    end
  rescue
    _ -> {:error, :invalid_public_api}
  end

  def apply_to(_, _, _), do: {:error, :invalid_public_api}

  defp pin(row, nil), do: {:ok, row}
  defp pin(%{projection: nil}, _), do: {:error, :projection_unavailable}

  defp pin(%{projection: p} = row, api) do
    with {:ok, shaped} <- shape(p, api["arguments"]),
         true <- api["arities"] == Compiler.arities(shaped) do
      name = api["name"]
      {:ok, %{row | selection: %{row.selection | name: name}, projection: %{shaped | name: name}}}
    else
      _ -> {:error, :public_api_drift}
    end
  end

  defp shape(%{ir: %{abi: "owned/3"}} = p, convention) do
    if convention == arguments(p), do: {:ok, p}, else: {:error, :unsupported_convention}
  end

  defp shape(%{ir: %{language: :python}, symbol: symbol} = p, "args_kwargs"),
    do:
      {:ok,
       %{p | fixed: nil, arity: if(symbol.kind in [:method, :attr, :set_attr], do: 4, else: 3)}}

  defp shape(%{ir: %{language: :python}, symbol: symbol} = p, "positional") do
    case Compiler.fixed_args(symbol) do
      nil -> {:error, :unsupported_convention}
      names -> {:ok, %{p | fixed: names, arity: 1 + length(names)}}
    end
  end

  defp shape(%{ir: %{language: :rust}} = p, "positional"), do: {:ok, p}
  defp shape(_, _), do: {:error, :unsupported_convention}

  defp arguments(%{ir: %{abi: "owned/3"}} = p) do
    if Compiler.SemanticIR.options?(p.ir), do: "positional_with_options", else: "positional"
  end

  defp arguments(%{fixed: nil, ir: %{language: :python}}), do: "args_kwargs"
  defp arguments(_), do: "positional"

  def describe(module, row) do
    p = row.projection

    %{
      "route" => row.route,
      "module" => module,
      "name" => p.name,
      "arities" => Compiler.arities(p),
      "arguments" => arguments(p),
      "returns" => "tagged_result",
      "outcome" => Compiler.outcome_name(p.name),
      "errors" => "structured"
    }
  end

  def digest(surface), do: Identity.digest({"snakebridge.public/1", surface})
end
