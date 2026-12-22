defmodule SnakeBridge.Runtime.Frontend do
  @moduledoc """
  Direct profile lowering. Generated calls instead use Definition at the
  executing authority. Its implementation may reuse these pure language
  helpers. No runtime frontend or function crosses placement.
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
