defmodule SnakeBridge.Compiler.Schema do
  @moduledoc """
  Closed semantic type algebra (Stage 2 of the unified 3-stage IR).

  Plain, closed data only. Supports nominal type registries (`{:ref, name}`),
  records, tagged variants, flat enums, bitflags, scoped/session resources,
  maps, tuples, sized scalars, and distinct omission (`omittable: true`) vs
  nullable (`{:option, T}`).

  Enforces the WIT resource invariant: `:borrow` and `:borrow_mut` handles are
  strictly forbidden anywhere in return position (only `:owned` handles may be
  returned across the boundary).
  """

  @type name :: String.t()
  @type scalar ::
          :unit
          | :bool
          | :i8
          | :i16
          | :i32
          | :i64
          | :u8
          | :u16
          | :u32
          | :u64
          | :f32
          | :f64
          | :utf8
          | :bytes
  @type ownership :: :borrow | :borrow_mut | :consume | :owned
  @type resource :: {:resource, name(), :scope | :session, ownership()}
  @type passing :: :positional_only | :positional_or_keyword | :keyword_only
  @type field :: {name(), :required | :omittable, value()}
  @type type_def ::
          {:record, [field()]}
          | {:variant, [{name(), value()}]}
          | {:enum, :i64 | :utf8, [{name(), integer() | String.t()}]}
          | {:flags, :u64, [{name(), non_neg_integer()}]}
          | {:resource,
             %{
               lifetime: :scope | :session,
               affinity: :serial | :send_sync,
               mutability: :immutable | :interior_mut | :exclusive_lane,
               finalizer: :drop | :fallible_close
             }}
  @type value ::
          scalar()
          | :bounded_dynamic
          | {:ref, name()}
          | {:list, value()}
          | {:map, value(), value()}
          | {:tuple, [value()]}
          | {:option, value()}
          | {:result, value(), value()}
          | {:record, name(), [field()]}
          | {:variant, name(), [{name(), value()}]}
          | {:enum, name(), :i64 | :utf8, [{name(), integer() | String.t()}]}
          | {:flags, name(), [{name(), non_neg_integer()}]}
          | resource()
  @type stream :: %{
          direction: :input | :output | :duplex,
          item: value(),
          ordering: :ordered | :unordered,
          loss: :lossless | :explicit_gap,
          termination: :cooperative | :isolate
        }
  @type signature :: %{
          required(:parameters) => [field()],
          required(:receiver) => nil | resource(),
          required(:result) => value(),
          required(:activity) => :unary | stream(),
          required(:effects) => :none | :read | :write | :unknown,
          required(:errors) => :outcome | :infallible | {:typed, value()} | :foreign_exception,
          required(:cancellation) => :no_rollback,
          optional(:types) => %{optional(name()) => type_def()}
        }

  @scalars [
    :unit,
    :bool,
    :i8,
    :i16,
    :i32,
    :i64,
    :u8,
    :u16,
    :u32,
    :u64,
    :f32,
    :f64,
    :utf8,
    :bytes,
    :bounded_dynamic
  ]

  def version, do: "snakebridge.schema/2"
  # Native call placement affects lowering only. Keep ownership, omission, and defaults.
  def projection(%{parameters: params} = semantic) when is_list(params) do
    fields =
      Enum.map(params, fn
        %{} = field -> Map.drop(field, [:kind, :passing])
        other -> other
      end)

    %{schema: version(), contract: %{semantic | parameters: fields}}
  end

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
          errors: errors,
          cancellation: :no_rollback
        } = sig,
        %{origin: origin, item: item, reviewed: sig}
      )
      when lang in [:python, :rust] and
             effects in [:none, :read, :write, :unknown] do
    allowed_keys = [
      :parameters,
      :receiver,
      :result,
      :activity,
      :effects,
      :errors,
      :cancellation,
      :types
    ]

    types = Map.get(sig, :types, %{})

    if Enum.all?(Map.keys(sig), &(&1 in allowed_keys)) and
         name?(origin) and name?(item) and
         valid_registry?(types) and
         fields?(fields, types, 0, MapSet.new()) and
         receiver?(recv) and
         valid_return?(out, types, 0, MapSet.new()) and
         valid_errors?(errors, types) and
         activity?(activity, types) do
      {:ok,
       struct!(SnakeBridge.Compiler.SemanticIR,
         language: lang,
         origin: %{status: :declared, family: origin},
         canonical_item: {origin, item},
         item: item,
         public_route: item,
         projection: "declared",
         abi: "declared",
         kind: :call,
         receiver: recv,
         types: types,
         eligibility: :declared,
         semantic: sig,
         lowering: %SnakeBridge.Compiler.LoweringPlan{abi: "declared"}
       )}
    else
      {:error, :unsupported_schema}
    end
  end

  def declare(_, _, _), do: {:error, :unreviewed}

  @doc "Verify a value type against an optional nominal TypeDef registry."
  def valid_type?(value, types \\ %{}),
    do: valid_registry?(types) and valid?(value, types, 0, MapSet.new())

  @doc "Verify a return value type, enforcing the WIT ban on borrowed handles in return position."
  def valid_return_type?(value, types \\ %{}),
    do: valid_registry?(types) and valid_return?(value, types, 0, MapSet.new())

  defp valid_registry?(types) when is_map(types) and map_size(types) <= 256 do
    Enum.all?(types, fn {k, defn} ->
      name?(k) and valid_type_def?(defn, types, MapSet.new([k]))
    end)
  end

  defp valid_registry?(_), do: false

  defp valid_type_def?({:record, fields}, types, seen), do: fields?(fields, types, 0, seen)

  defp valid_type_def?({:variant, variants}, types, seen),
    do: variants?(variants, types, 0, seen)

  defp valid_type_def?({:enum, repr, cases}, _types, _seen), do: enum_cases?(repr, cases)
  defp valid_type_def?({:flags, :u64, bits}, _types, _seen), do: flag_bits?(bits)

  defp valid_type_def?(
         {:resource,
          %{
            lifetime: life,
            affinity: aff,
            mutability: mut,
            finalizer: fin
          } = cfg},
         _types,
         _seen
       )
       when map_size(cfg) == 4 do
    life in [:scope, :session] and aff in [:serial, :send_sync] and
      mut in [:immutable, :interior_mut, :exclusive_lane] and fin in [:drop, :fallible_close]
  end

  defp valid_type_def?(_, _, _), do: false

  defp valid_errors?(:outcome, _), do: true
  defp valid_errors?(:infallible, _), do: true
  defp valid_errors?(:foreign_exception, _), do: true

  defp valid_errors?({:typed, v}, types),
    do: valid_return?(v, types, 0, MapSet.new())

  defp valid_errors?(_, _), do: false

  defp receiver?(nil), do: true
  defp receiver?(recv), do: resource?(recv)

  defp name?(x), do: is_binary(x) and byte_size(x) in 1..256 and String.valid?(x)

  defp resource?({:resource, n, s, o}),
    do: name?(n) and s in [:scope, :session] and o in [:borrow, :borrow_mut, :consume, :owned]

  defp resource?(_), do: false

  defp activity?(:unary, _), do: true

  defp activity?(%{direction: d, item: i, ordering: o, loss: l, termination: t} = m, types),
    do:
      map_size(m) == 5 and d in [:input, :output, :duplex] and o in [:ordered, :unordered] and
        l in [:lossless, :explicit_gap] and t in [:cooperative, :isolate] and
        valid_return?(i, types, 0, MapSet.new())

  defp activity?(_, _), do: false

  defp fields?(xs, types, d, seen) when is_list(xs) and length(xs) <= 256 do
    Enum.all?(xs, fn
      {n, k, v} -> name?(n) and k in [:required, :omittable] and valid?(v, types, d + 1, seen)
      _ -> false
    end) and Enum.uniq_by(xs, &elem(&1, 0)) == xs
  end

  defp fields?(_, _, _, _), do: false

  defp variants?(variants, types, d, seen)
       when is_list(variants) and length(variants) in 1..256 do
    Enum.all?(variants, fn
      {k, v} -> name?(k) and valid?(v, types, d + 1, seen)
      _ -> false
    end) and Enum.uniq_by(variants, &elem(&1, 0)) == variants
  end

  defp variants?(_, _, _, _), do: false

  defp enum_cases?(:i64, cases) when is_list(cases) and length(cases) in 1..256 do
    Enum.all?(cases, fn
      {k, v} ->
        name?(k) and is_integer(v) and v >= -9_223_372_036_854_775_808 and
          v <= 9_223_372_036_854_775_807

      _ ->
        false
    end) and Enum.uniq_by(cases, &elem(&1, 0)) == cases
  end

  defp enum_cases?(:utf8, cases) when is_list(cases) and length(cases) in 1..256 do
    Enum.all?(cases, fn
      {k, v} -> name?(k) and name?(v)
      _ -> false
    end) and Enum.uniq_by(cases, &elem(&1, 0)) == cases
  end

  defp enum_cases?(_, _), do: false

  defp flag_bits?(bits) when is_list(bits) and length(bits) in 1..64 do
    Enum.all?(bits, fn
      {k, mask} -> name?(k) and is_integer(mask) and mask >= 0 and mask <= 0xFFFFFFFFFFFFFFFF
      _ -> false
    end) and Enum.uniq_by(bits, &elem(&1, 0)) == bits
  end

  defp flag_bits?(_), do: false

  defp valid?(_, _, d, _) when d > 32, do: false
  defp valid?(v, _, _, _) when v in @scalars, do: true

  defp valid?({:ref, name}, types, d, seen) do
    if name?(name) and Map.has_key?(types, name) and not MapSet.member?(seen, name) do
      case Map.fetch!(types, name) do
        {:resource, _} -> true
        defn -> valid_type_def?(defn, types, MapSet.put(seen, name)) and d < 32
      end
    else
      false
    end
  end

  defp valid?({k, x}, types, d, seen) when k in [:list, :option],
    do: valid?(x, types, d + 1, seen)

  defp valid?({:map, k, v}, types, d, seen),
    do: valid?(k, types, d + 1, seen) and valid?(v, types, d + 1, seen)

  defp valid?({:tuple, xs}, types, d, seen) when is_list(xs) and length(xs) in 1..32,
    do: Enum.all?(xs, &valid?(&1, types, d + 1, seen))

  defp valid?({:result, x, y}, types, d, seen),
    do: valid?(x, types, d + 1, seen) and valid?(y, types, d + 1, seen)

  defp valid?({:record, n, fields}, types, d, seen),
    do: name?(n) and fields?(fields, types, d, seen)

  defp valid?({:variant, n, variants}, types, d, seen),
    do: name?(n) and variants?(variants, types, d, seen)

  defp valid?({:enum, n, repr, cases}, _types, _d, _seen),
    do: name?(n) and enum_cases?(repr, cases)

  defp valid?({:flags, n, bits}, _types, _d, _seen),
    do: name?(n) and flag_bits?(bits)

  defp valid?(x, _, _, _), do: resource?(x)

  # WIT return-position invariant: borrowed handles (`:borrow`, `:borrow_mut`)
  # can never escape a call frame in any return type (direct or nested).
  defp valid_return?(_, _, d, _) when d > 32, do: false
  defp valid_return?({:resource, _, _, o}, _, _, _) when o in [:borrow, :borrow_mut], do: false
  defp valid_return?(v, _, _, _) when v in @scalars, do: true

  defp valid_return?({:ref, name}, types, d, seen) do
    if name?(name) and Map.has_key?(types, name) and not MapSet.member?(seen, name) do
      next = MapSet.put(seen, name)

      case Map.fetch!(types, name) do
        {:resource, _} -> true
        {:record, fields} -> return_fields?(fields, types, d + 1, next)
        {:variant, variants} -> return_variants?(variants, types, d + 1, next)
        {:enum, repr, cases} -> enum_cases?(repr, cases)
        {:flags, :u64, bits} -> flag_bits?(bits)
        _ -> false
      end
    else
      false
    end
  end

  defp valid_return?({k, x}, types, d, seen) when k in [:list, :option],
    do: valid_return?(x, types, d + 1, seen)

  defp valid_return?({:map, k, v}, types, d, seen),
    do: valid_return?(k, types, d + 1, seen) and valid_return?(v, types, d + 1, seen)

  defp valid_return?({:tuple, xs}, types, d, seen) when is_list(xs) and length(xs) in 1..32,
    do: Enum.all?(xs, &valid_return?(&1, types, d + 1, seen))

  defp valid_return?({:result, x, y}, types, d, seen),
    do: valid_return?(x, types, d + 1, seen) and valid_return?(y, types, d + 1, seen)

  defp valid_return?({:record, n, fields}, types, d, seen),
    do: name?(n) and return_fields?(fields, types, d, seen)

  defp valid_return?({:variant, n, variants}, types, d, seen),
    do: name?(n) and return_variants?(variants, types, d, seen)

  defp valid_return?({:enum, n, repr, cases}, _types, _d, _seen),
    do: name?(n) and enum_cases?(repr, cases)

  defp valid_return?({:flags, n, bits}, _types, _d, _seen),
    do: name?(n) and flag_bits?(bits)

  defp valid_return?(x, _, _, _), do: resource?(x)

  defp return_fields?(xs, types, d, seen) when is_list(xs) and length(xs) <= 256 do
    Enum.all?(xs, fn
      {n, k, v} ->
        name?(n) and k in [:required, :omittable] and valid_return?(v, types, d + 1, seen)

      _ ->
        false
    end) and Enum.uniq_by(xs, &elem(&1, 0)) == xs
  end

  defp return_fields?(_, _, _, _), do: false

  defp return_variants?(variants, types, d, seen)
       when is_list(variants) and length(variants) in 1..256 do
    Enum.all?(variants, fn
      {k, v} -> name?(k) and valid_return?(v, types, d + 1, seen)
      _ -> false
    end) and Enum.uniq_by(variants, &elem(&1, 0)) == variants
  end

  defp return_variants?(_, _, _, _), do: false
end
