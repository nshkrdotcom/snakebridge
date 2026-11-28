defmodule SnakeBridge.Compiler.Frontend do
  @moduledoc """
  A trusted, explicitly selected compiler dialect. Semantic validation and
  native argument syntax belong here. Its emitted module calls the shared
  execution facade using an adapter-owned Operation. The returned public
  arity is the one used by the planner for collision and export checks.
  """
  @callback type_extension(String.t(), pos_integer(), term()) :: :ok | {:error, term()}
  @callback binding(SnakeBridge.Compiler.IR.Symbol.t()) ::
              {:ok, %{required(:arity) => non_neg_integer(), optional(atom()) => term()}}
              | {:error, term()}
  @callback emit(module(), [map()], [{atom(), non_neg_integer()}]) ::
              {:ok, String.t()} | {:error, term()}
end
