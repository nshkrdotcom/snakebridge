defmodule SnakeBridge.Rust do
  @moduledoc "Copied, positional Rust ABI. No Python result policy, kwargs or live references."
  alias SnakeBridge.Context
  alias Snakepit.Core.{Contract, Error, Operation, Outcome, Requirements}
  @abi "snakebridge.rust/1"

  def lower(%Context{scope: nil, result_policy: policy} = context,
            %{abi: @abi, generation_id: id, name: name, args: types, result: result},
            args, kwargs)
      when policy in [:copy, :strict_copy] and is_list(args) and is_list(types) and
           kwargs == %{} and result in ["bool", "String", "i64"] do
    req = context.requirements || %Requirements{}
    interfaces = Map.get(req.capabilities, "interfaces", %{})

    with true <- Contract.id?(name) and Contract.id?(id),
         true <- length(args) == length(types) and length(types) <= 16,
         true <- Enum.zip(types, args) |> Enum.all?(fn {type, value} -> valid?(type, value) end),
         true <- is_map(interfaces),
         approved = Map.get(interfaces, @abi, %{}),
         true <- is_map(approved) and Map.get(approved, id, true) == true do
      caps = Map.put(req.capabilities, "interfaces", Map.put(interfaces, @abi, Map.put(approved, id, true)))
      op = %Operation{namespace: @abi, name: name, payload: %{"interface" => id, "args" => args}}
      {:ok, %{context | requirements: %{req | capabilities: caps}}, op}
    else
      _ -> {:error, Error.new(:invalid_rust_call)}
    end
  end

  def lower(_, _, _, _), do: {:error, Error.new(:unsupported_rust_call)}

  def check_result(%Outcome{status: :completed, error: nil, value: value} = outcome, type) do
    if valid?(type, value) do
      outcome
    else
      %{outcome | status: :unknown, value: nil, error: Error.new(:invalid_rust_settlement)}
    end
  end

  def check_result(outcome, _), do: outcome

  defp valid?("bool", value), do: is_boolean(value)
  defp valid?("String", value), do: is_binary(value) and String.valid?(value)
  defp valid?("i64", value), do: is_integer(value) and value in -9_223_372_036_854_775_808..9_223_372_036_854_775_807
  defp valid?(_, _), do: false
end
