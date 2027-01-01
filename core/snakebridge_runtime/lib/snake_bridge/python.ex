defmodule SnakeBridge.Python do
  @moduledoc """
  Python operation and value lowering. Keywords are literal Python data; controls
  never occupy the kwargs map. Omission is an absent argument, not a sentinel
  inserted into the Python call. Live handles use the neutral core identity.
  """
  @behaviour SnakeBridge.Runtime.Frontend
  alias Snakepit.Core.{Error, Handle, Operation, OperationRef, Value}
  alias Snakepit.Core.Value.{Bytes, Extension}

  @callable [:call, :construct, :class_method, :static_method]
  @instance [:method, :attr, :set_attr]
  @module_targets @callable ++ [:get]

  def tuple(values) when is_list(values),
    do: %Extension{namespace: "python", name: "tuple", value: values}

  def set(values) when is_list(values),
    do: %Extension{namespace: "python", name: "set", value: values}

  def dict(pairs) when is_list(pairs),
    do: %Extension{namespace: "python", name: "dict", value: pairs}

  def bytes(value) when is_binary(value), do: %Bytes{data: value}

  def nonfinite(value) when value in [:nan, :infinity, :negative_infinity],
    do: %Extension{namespace: "python", name: "float", value: Atom.to_string(value)}

  @impl true
  def lower(_controls, descriptor, args, kwargs) do
    with {:ok, operation} <- lower(descriptor, args, kwargs), do: {:ok, operation, nil}
  end

  @impl true
  def validate_result(_value, _descriptor), do: :ok

  def lower(%{kind: kind, path: path} = descriptor, args, kwargs)
      when is_list(args) and length(args) <= 64 do
    with true <- kind in (@callable ++ @instance ++ [:get]),
         true <- path?(path),
         {:ok, pairs} <- keyword_pairs(kwargs),
         true <- argument_shape?(kind, args, pairs),
         {:ok, subject} <- subject(kind, descriptor),
         {:ok, ref} <- operation_ref(descriptor),
         payload =
           subject |> Map.merge(%{"path" => path, "args" => args, "kwargs" => dict(pairs)}),
         :ok <- Value.validate(payload) do
      {:ok,
       %Operation{
         namespace: "snakebridge.python/2",
         name: Atom.to_string(kind),
         payload: payload,
         ref: ref
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, Error.new(:invalid_python_operation)}
    end
  end

  def lower(_, _, _), do: {:error, Error.new(:invalid_python_operation)}

  def cursor_operation(name, %Handle{kind: "iterator"} = handle)
      when name in [:next, :close_cursor] do
    {:ok,
     %Operation{
       namespace: "snakebridge.python/2",
       name: Atom.to_string(name),
       payload: %{"receiver" => handle, "args" => [], "kwargs" => %{}}
     }}
  end

  def cursor_operation(_, _), do: {:error, Error.new(:invalid_cursor)}

  def keyword_pairs(kwargs)
      when is_map(kwargs) and not is_struct(kwargs) and map_size(kwargs) <= 64,
      do: keyword_pairs(Map.to_list(kwargs))

  def keyword_pairs(kwargs) when is_list(kwargs) and length(kwargs) <= 64 do
    if Enum.all?(kwargs, fn
         {key, _} when is_binary(key) -> String.valid?(key)
         [key, _] when is_binary(key) -> String.valid?(key)
         _ -> false
       end) do
      pairs =
        Enum.map(kwargs, fn
          {key, value} -> [key, value]
          pair -> pair
        end)

      keys = Enum.map(pairs, &hd/1)
      if Enum.uniq(keys) == keys, do: {:ok, pairs}, else: {:error, Error.new(:duplicate_keyword)}
    else
      {:error, Error.new(:invalid_keywords)}
    end
  end

  def keyword_pairs(_), do: {:error, Error.new(:invalid_keywords)}

  defp subject(kind, %{receiver: %Handle{kind: kind_name} = handle})
       when kind in @instance and kind_name != "iterator",
       do: {:ok, %{"receiver" => handle}}

  defp subject(kind, %{module: module}) when kind in @module_targets do
    if is_binary(module) and byte_size(module) in 1..1024 and String.valid?(module),
      do: {:ok, %{"module" => module}},
      else: {:error, Error.new(:invalid_python_module)}
  end

  defp subject(_, _), do: {:error, Error.new(:invalid_python_target)}

  defp operation_ref(%{operation_id: op, interface_id: interface}) do
    if OperationRef.valid?(OperationRef.new(op, interface)),
      do: {:ok, OperationRef.new(op, interface)},
      else: {:error, Error.new(:invalid_python_operation)}
  end

  defp operation_ref(descriptor) do
    if Map.has_key?(descriptor, :operation_id) or Map.has_key?(descriptor, :interface_id),
      do: {:error, Error.new(:invalid_python_operation)},
      else: {:ok, nil}
  end

  defp path?(path) do
    is_list(path) and length(path) in 1..32 and
      Enum.all?(path, &(is_binary(&1) and byte_size(&1) in 1..1024 and String.valid?(&1)))
  end

  defp argument_shape?(kind, args, kwargs) when kind in [:get, :attr],
    do: args == [] and kwargs == []

  defp argument_shape?(:set_attr, [_], kwargs), do: kwargs == []
  defp argument_shape?(:set_attr, _, _), do: false
  defp argument_shape?(_, _, _), do: true
end
