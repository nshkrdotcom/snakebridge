defmodule SnakeBridge.Runtime.Frontend do
  @moduledoc """
  Trusted local semantic lowering and result check. The host selects a finite ABI
  map at context construction. Descriptors choose an existing key, not a module.
  Lowering must be side-effect-free with respect to the foreign operation; the
  executor owns admission and effects. Settlement checks must preserve unknown
  and rejected outcomes and may never turn ambiguity into success or replay.
  """
  @callback lower(%{scoped?: boolean(), result_policy: atom()}, map(), list(), term()) ::
    {:ok, Snakepit.Core.Operation.t(), Snakepit.Core.Requirements.t() | nil} |
    {:error, Snakepit.Core.Error.t()}
  @callback validate_result(Snakepit.Core.Value.t(), map()) :: :ok | :error
  def builtins, do: %{2 => SnakeBridge.Python, "snakebridge.rust/1" => SnakeBridge.Rust}
  def valid?(adapters) when is_map(adapters) and map_size(adapters) <= 32 do
    Enum.all?(adapters, fn {abi, adapter} ->
      (is_integer(abi) or is_binary(abi)) and is_atom(adapter) and adapter not in [nil, true, false] and
        Code.ensure_loaded?(adapter) and function_exported?(adapter, :lower, 4) and function_exported?(adapter, :validate_result, 2)
    end)
  end
  def valid?(_), do: false
end
