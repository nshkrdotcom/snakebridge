defmodule SnakeBridge.Python do
  @moduledoc """
  The Python v1 descriptor belongs to the frontend and guest adapter. Control
  options are outside this envelope. All string kwargs including "__runtime__"
  are Python data. A keyword list supplied as a positional argument is never
  reinterpreted as control data. Use semantic tuple extensions for tuple values.

  The neutral runtime validates every embedded handle against its authoritative
  bound scope and exact route on submission. This module owns no registry.
  """
  alias Snakepit.Contract.{Error, Handle, Operation}

  def lower(opcode, target, args, kwargs)
      when is_list(args) and is_map(kwargs) and not is_struct(kwargs) do
    payload = %{"target" => target, "args" => args, "kwargs" => kwargs}

    with true <- valid_target?(opcode, target),
         true <- valid_arguments?(opcode, args, kwargs),
         :ok <- Snakepit.Value.validate(payload) do
      {:ok,
       %Operation{dialect: "python", version: 1, opcode: Atom.to_string(opcode), payload: payload}}
    else
      false -> {:error, Error.new(:invalid_python_operation)}
      {:error, _} = error -> error
    end
  end

  def lower(_, _, _, _), do: {:error, Error.new(:invalid_python_operation)}

  defp valid_target?(op, [module, name]) when op in [:call, :construct, :get],
    do: Snakepit.Contract.id?(module) and Snakepit.Contract.id?(name)

  defp valid_target?(op, [%Handle{}, name]) when op in [:method, :attr, :set_attr],
    do: Snakepit.Contract.id?(name)

  defp valid_target?(:release, %Handle{}), do: true
  defp valid_target?(op, %Handle{kind: "iterator"}) when op in [:next, :close_cursor], do: true
  defp valid_target?(_, _), do: false

  defp valid_arguments?(op, args, kwargs)
       when op in [:get, :attr, :release, :next, :close_cursor],
       do: args == [] and kwargs == %{}

  defp valid_arguments?(:set_attr, [_], kwargs), do: kwargs == %{}
  defp valid_arguments?(:set_attr, _, _), do: false
  defp valid_arguments?(_, _, _), do: true
end
