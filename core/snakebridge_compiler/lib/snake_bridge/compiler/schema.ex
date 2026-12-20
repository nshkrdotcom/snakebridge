defmodule SnakeBridge.Compiler.Schema do
  @moduledoc """
  Callable semantic algebra. Plain, closed data only. Preserve field order,
  tag spelling, omission, receiver ownership and distinct error channels.
  Named references resolve in a bounded reviewed declaration set. Reject
  unresolved cycles, duplicate names, unbounded nesting and unsupported
  lowerings before emitting a wrapper, catalog or guest entry.
  """
  @type name :: String.t()
  @type scalar :: :unit | :bool | :utf8 | :bytes | :i64 | :u64 | :f64
  @type ownership :: :borrow | :borrow_mut | :consume | :owned
  @type resource :: {:resource, name(), :scope | :session, ownership()}
  @type field :: {name(), :required | :omittable, value()}
  @type value :: scalar() | :bounded_dynamic | {:list, value()} | {:option, value()} |
    {:result, value(), value()} | {:record, name(), [field()]} |
    {:variant, name(), [{name(), value()}]} | resource()
  @type stream :: %{direction: :input | :output | :duplex, item: value(),
    ordering: :ordered | :unordered, loss: :lossless | :explicit_gap,
    termination: :cooperative | :isolate}
  @type signature :: %{parameters: [field()], receiver: nil | resource(), result: value(),
    activity: :unary | stream(), effects: :none | :read | :write | :unknown,
    errors: :outcome, cancellation: :no_rollback}

  def version, do: "snakebridge.schema/1"
  def projection(semantic), do: %{schema: version(), contract: semantic}

  @doc "Review one declared callable against captured native evidence before selection."
  @spec declare(:rust | :python, signature(), map()) :: {:ok, struct()} | {:error, atom()}
  def declare(_language, _signature, _evidence), do: {:error, :not_implemented}
end
