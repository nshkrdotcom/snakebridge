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
  @type value ::
          scalar()
          | :bounded_dynamic
          | {:list, value()}
          | {:option, value()}
          | {:result, value(), value()}
          | {:record, name(), [field()]}
          | {:variant, name(), [{name(), value()}]}
          | resource()
  @type stream :: %{
          direction: :input | :output | :duplex,
          item: value(),
          ordering: :ordered | :unordered,
          loss: :lossless | :explicit_gap,
          termination: :cooperative | :isolate
        }
  @type signature :: %{
          parameters: [field()],
          receiver: nil | resource(),
          result: value(),
          activity: :unary | stream(),
          effects: :none | :read | :write | :unknown,
          errors: :outcome,
          cancellation: :no_rollback
        }

  def version, do: "snakebridge.schema/1"
  def projection(semantic), do: %{schema: version(), contract: semantic}

  @doc "Review one declared callable against captured native evidence before selection."
  @spec declare(:rust | :python, signature(), map()) :: {:ok, struct()} | {:error, atom()}
  def declare(
        lang,
        %{
          parameters: fields,
          receiver: recv,
          result: out,
          activity: activity,
          effects: effects,
          errors: :outcome,
          cancellation: :no_rollback
        } = sig,
        %{origin: origin, item: item, reviewed: sig}
      )
      when lang in [:python, :rust] and map_size(sig) == 7 and
             effects in [:none, :read, :write, :unknown] do
    if name?(origin) and name?(item) and fields?(fields, 0) and receiver?(recv) and
         valid?(out, 0) and activity?(activity) do
      {:ok,
       struct!(SnakeBridge.Compiler.OperationIR,
         language: lang,
         origin: %{status: :declared, family: origin},
         item: item,
         projection: "declared",
         abi: "declared",
         kind: :call,
         semantic: sig,
         lowering: :unselected
       )}
    else
      {:error, :unsupported_schema}
    end
  end

  def declare(_, _, _), do: {:error, :unreviewed}
  defp receiver?(nil), do: true
  defp receiver?(recv), do: resource?(recv)

  defp name?(x), do: is_binary(x) and byte_size(x) in 1..256 and String.valid?(x)

  defp resource?({:resource, n, s, o}),
    do: name?(n) and s in [:scope, :session] and o in [:borrow, :borrow_mut, :consume, :owned]

  defp resource?(_), do: false
  defp activity?(:unary), do: true

  defp activity?(%{direction: d, item: i, ordering: o, loss: l, termination: t} = m),
    do:
      map_size(m) == 5 and d in [:input, :output, :duplex] and o in [:ordered, :unordered] and
        l in [:lossless, :explicit_gap] and t in [:cooperative, :isolate] and valid?(i, 0)

  defp activity?(_), do: false

  defp fields?(xs, d) when is_list(xs) and length(xs) <= 256 do
    Enum.all?(xs, fn
      {n, k, v} -> name?(n) and k in [:required, :omittable] and valid?(v, d + 1)
      _ -> false
    end) and Enum.uniq_by(xs, &elem(&1, 0)) == xs
  end

  defp fields?(_, _), do: false
  defp valid?(_, d) when d > 32, do: false

  defp valid?(v, _) when v in [:unit, :bool, :utf8, :bytes, :i64, :u64, :f64, :bounded_dynamic],
    do: true

  defp valid?({k, x}, d) when k in [:list, :option], do: valid?(x, d + 1)
  defp valid?({:result, x, y}, d), do: valid?(x, d + 1) and valid?(y, d + 1)
  defp valid?({:record, n, fields}, d), do: name?(n) and fields?(fields, d)

  defp valid?({:variant, n, variants}, d) when is_list(variants) and length(variants) in 1..256 do
    name?(n) and
      Enum.all?(variants, fn
        {k, v} -> name?(k) and valid?(v, d + 1)
        _ -> false
      end) and Enum.uniq_by(variants, &elem(&1, 0)) == variants
  end

  defp valid?(x, _), do: resource?(x)
end
