defmodule SnakeBridge.Rust do
  @moduledoc """
  Copied positional Rust lowering for trusted reviewed catalogs. Public direct
  reflection cannot select this referenced ABI; generated semantic invocations
  are resolved by Authority. No Python kwargs or live references are accepted.
  """
  @behaviour SnakeBridge.Runtime.Frontend
  alias Snakepit.Core.{Contract, Error, Operation, OperationRef}
  @abi "snakebridge.rust/1"

  @impl true
  def lower(
        %{scoped?: false, result_policy: policy},
        %{abi: @abi, operation_id: op_id, interface_id: interface, args: types, result: result},
        args,
        kwargs
      )
      when policy in [:copy, :strict_copy] and is_list(args) and is_list(types) and
             kwargs == %{} and result in ["bool", "String", "i64"] do
    with true <- Contract.id?(op_id) and Contract.id?(interface),
         true <- length(args) == length(types) and length(types) <= 16,
         true <- Enum.zip(types, args) |> Enum.all?(fn {type, value} -> valid?(type, value) end) do
      op = %Operation{
        namespace: @abi,
        name: op_id,
        ref: OperationRef.new(op_id, interface),
        payload: %{"args" => args}
      }

      {:ok, op, nil}
    else
      {:error, _} = error -> error
      _ -> {:error, Error.new(:invalid_rust_call)}
    end
  end

  def lower(_, _, _, _), do: {:error, Error.new(:unsupported_rust_call)}

  @impl true
  def validate_result(value, %{result: type}), do: if(valid?(type, value), do: :ok, else: :error)

  defp valid?("bool", value), do: is_boolean(value)
  defp valid?("String", value), do: is_binary(value) and String.valid?(value)

  defp valid?("i64", value),
    do: is_integer(value) and value in -9_223_372_036_854_775_808..9_223_372_036_854_775_807

  defp valid?(_, _), do: false
end
