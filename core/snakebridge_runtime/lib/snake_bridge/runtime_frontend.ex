defmodule SnakeBridge.Runtime.Frontend do
  @moduledoc """
  Trusted local semantic lowering and result check. The host selects a finite ABI
  map at context construction. Descriptors choose an existing key, not a module.
  Lowering must be side-effect-free with respect to the foreign operation; the
  executor owns admission and effects. Settlement checks must preserve unknown
  and rejected outcomes and may never turn ambiguity into success or replay.
  """
  @callback lower(SnakeBridge.Context.t(), map(), list(), term()) ::
    {:ok, SnakeBridge.Context.t(), Snakepit.Core.Operation.t()} | {:error, Snakepit.Core.Error.t()}
  @callback check_result(Snakepit.Core.Outcome.t(), map()) :: Snakepit.Core.Outcome.t()
  def builtins, do: %{2 => SnakeBridge.Python, "snakebridge.rust/1" => SnakeBridge.Rust}
  def valid?(adapters) when is_map(adapters) and map_size(adapters) <= 32 do
    Enum.all?(adapters, fn {abi, adapter} ->
      (is_integer(abi) or is_binary(abi)) and is_atom(adapter) and adapter not in [nil, true, false] and
        Code.ensure_loaded?(adapter) and function_exported?(adapter, :lower, 4) and function_exported?(adapter, :check_result, 2)
    end)
  end
  def valid?(_), do: false
end
