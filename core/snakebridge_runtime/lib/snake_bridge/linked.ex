defmodule SnakeBridge.Linked do
  @moduledoc "Operations exposed by the linked guest profile using the closed Phase 3 type system."
  @behaviour Snakepit.Core.Definition
  import Bitwise
  alias Snakepit.Core.{Error, Handle, Operation, Value, Value.Bytes}

  @primitives ~w(unit boolean i8 i16 i32 i64 u8 u16 u32 u64 f32 f64 string bytes json dynamic)
  @call_kinds ~w(call construct method class_method static_method attr set_attr)
  @modes ~w(borrow borrow_mut consume)
  @ident ~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/

  @int_ranges %{
    "i8" => {-128, 127},
    "i16" => {-32_768, 32_767},
    "i32" => {-2_147_483_648, 2_147_483_647},
    "i64" => {-9_223_372_036_854_775_808, 9_223_372_036_854_775_807},
    "u8" => {0, 255},
    "u16" => {0, 65_535},
    "u32" => {0, 4_294_967_295},
    "u64" => {0, 18_446_744_073_709_551_615}
  }

  @impl true
  def lower(%{spec: spec, ref: ref}, slots, scoped) do
    with true <- supported?(spec) and is_map(slots) and not is_struct(slots),
         true <-
           scoped or
             (not contains_handle?(spec["output"]) and
                not Enum.any?(spec["parameters"], &contains_handle?(&1["type"]))),
         :ok <- Value.validate_slots(slots),
         true <- parameters?(slots, spec["parameters"]) do
      payload = %Operation.Slots{values: slots}

      {:ok,
       %Operation{ref: ref, namespace: spec["language"], name: spec["name"], payload: payload}}
    else
      _ -> {:error, Error.new(:invalid_arguments)}
    end
  end

  @impl true
  def validate_result(%{spec: spec}, v),
    do:
      if(supported?(spec) and Value.validate(v) == :ok and valid?(spec["output"], v, 32),
        do: :ok,
        else: :error
      )

  @doc "Return true when the output type directly or optionally produces a Handle."
  def returns_handle?(%{"handle" => _}), do: true
  def returns_handle?(%{"option" => %{"handle" => _}}), do: true
  def returns_handle?(_), do: false

  @doc "Return the slot names for the requested handle access mode."
  def handle_slots(parameters, mode) do
    for %{"name" => name, "mode" => ^mode} <- parameters, do: name
  end

  @doc "Return true when a type descriptor contains any handle (direct or nested)."
  def contains_handle?(%{"handle" => _}), do: true
  def contains_handle?(%{"list" => elem}), do: contains_handle?(elem)
  def contains_handle?(%{"map" => val}), do: contains_handle?(val)
  def contains_handle?(%{"option" => inner}), do: contains_handle?(inner)

  def contains_handle?(%{"tuple" => elems}) when is_list(elems),
    do: Enum.any?(elems, &contains_handle?/1)

  def contains_handle?(%{"record" => fields}) when is_list(fields),
    do: Enum.any?(fields, &contains_handle?(&1["type"]))

  def contains_handle?(%{"variant" => cases}) when is_map(cases),
    do: Enum.any?(cases, fn {_, v} -> contains_handle?(v) end)

  def contains_handle?(_), do: false

  defp parameters?(values, rules) do
    Enum.reduce_while(rules, {values, false}, fn rule, {left, hole} ->
      positional = rule["passing"] == "positional"

      case Map.fetch(left, rule["name"]) do
        :error ->
          if rule["required"], do: {:halt, :error}, else: {:cont, {left, hole or positional}}

        {:ok, value} ->
          if not (hole and positional) and parameter?(rule, value),
            do: {:cont, {Map.delete(left, rule["name"]), hole}},
            else: {:halt, :error}
      end
    end)
    |> case do
      {left, _} -> map_size(left) == 0
      :error -> false
    end
  end

  defp parameter?(%{"nullable" => true}, nil), do: true

  defp parameter?(%{"min" => lo, "max" => hi, "type" => t}, v),
    do: valid?(t, v, 32) and is_integer(v) and v >= lo and v <= hi

  defp parameter?(rule, v), do: valid?(rule["type"], v, 32)

  @doc false
  def supported?(
        %{
          "parameters" => rules,
          "output" => output,
          "language" => lang
        } = spec
      )
      when is_list(rules) and length(rules) <= 64 and
             lang in ["python", "rust"] do
    call_kind = Map.get(spec, "call_kind", "call")

    call_kind in @call_kinds and
      Enum.all?(rules, &rule?/1) and
      Enum.uniq_by(rules, & &1["name"]) == rules and
      not Map.has_key?(spec, "keywords") and
      Enum.all?(Enum.with_index(rules), fn {rule, index} ->
        rule["passing"] != "receiver" or
          (index == 0 and rule["required"] and call_kind in ["method", "attr", "set_attr"])
      end) and
      (lang != "rust" or
         Enum.all?(rules, &(&1["kind"] == "positional_only" and &1["passing"] == "positional"))) and
      type_spec?(output, 32) and
      output_handle_shape?(output)
  end

  def supported?(_), do: false

  # Snakepit publishes top-level returned handles (or nil for Option<Handle>),
  # never handles nested inside returned copied containers.
  defp output_handle_shape?(%{"handle" => _}), do: true
  defp output_handle_shape?(%{"option" => %{"handle" => _}}), do: true
  defp output_handle_shape?(other), do: not contains_handle?(other)

  @rule_keys MapSet.new(~w(name type required nullable min max mode kind passing))
  defp rule?(%{"name" => name, "type" => t, "required" => req} = r)
       when is_binary(name) and is_boolean(req) do
    Regex.match?(@ident, name) and
      Enum.all?(Map.keys(r), &MapSet.member?(@rule_keys, &1)) and
      Enum.all?(~w(name type required nullable mode kind passing), &Map.has_key?(r, &1)) and
      type_spec?(t, 32) and valid_passing?(r) and
      valid_nullable?(r) and
      valid_bounds?(r, t) and
      valid_mode?(r, t)
  end

  defp rule?(_), do: false

  defp valid_nullable?(%{"nullable" => n}), do: is_boolean(n)
  defp valid_nullable?(_), do: false

  defp valid_passing?(%{"kind" => "positional_only", "passing" => p}),
    do: p in ["positional", "receiver"]

  defp valid_passing?(%{"kind" => k, "passing" => "keyword"}),
    do: k in ["positional_or_keyword", "keyword_only"]

  defp valid_passing?(_), do: false

  defp valid_bounds?(%{"min" => lo, "max" => hi}, t) when is_integer(lo) and is_integer(hi) do
    case Map.fetch(@int_ranges, t) do
      {:ok, {min_v, max_v}} -> lo <= hi and lo >= min_v and hi <= max_v
      :error -> false
    end
  end

  defp valid_bounds?(r, _) do
    not Map.has_key?(r, "min") and not Map.has_key?(r, "max")
  end

  defp valid_mode?(%{"mode" => mode}, %{"handle" => _}), do: mode in @modes
  defp valid_mode?(%{"mode" => "copy"}, _), do: true
  defp valid_mode?(_, _), do: false

  @doc "Validate a closed type descriptor."
  def type_spec?(_, depth) when depth < 0, do: false
  def type_spec?(t, _) when t in @primitives, do: true

  def type_spec?(%{"positive" => t, "max" => n} = m, _)
      when map_size(m) == 2 and t in ["u32", "u64"],
      do: is_integer(n) and n > 0 and valid?(t, n, 0)

  def type_spec?(%{"json_document" => repr} = m, _)
      when map_size(m) == 1 and repr in ["string", "bytes"], do: true

  def type_spec?(%{"handle" => kind} = m, _) when map_size(m) == 1 and is_binary(kind),
    do: Regex.match?(@ident, kind)

  def type_spec?(%{"list" => elem} = m, depth) when map_size(m) == 1,
    do: type_spec?(elem, depth - 1)

  def type_spec?(%{"map" => val} = m, depth) when map_size(m) == 1,
    do: type_spec?(val, depth - 1)

  def type_spec?(%{"option" => inner} = m, depth) when map_size(m) == 1,
    do: type_spec?(inner, depth - 1)

  def type_spec?(%{"tuple" => elems} = m, depth)
      when map_size(m) == 1 and is_list(elems) and length(elems) in 1..32,
      do: Enum.all?(elems, &type_spec?(&1, depth - 1))

  def type_spec?(%{"record" => fields} = m, depth)
      when map_size(m) == 1 and is_list(fields) and length(fields) in 1..64 do
    Enum.all?(fields, fn
      %{"name" => name, "type" => t, "required" => req} = f
      when map_size(f) == 3 and is_binary(name) and is_boolean(req) ->
        Regex.match?(@ident, name) and type_spec?(t, depth - 1)

      _ ->
        false
    end) and Enum.uniq_by(fields, & &1["name"]) == fields
  end

  def type_spec?(%{"enum" => %{"repr" => "i64", "values" => vals} = e} = m, _)
      when map_size(m) == 1 and map_size(e) == 2 and is_list(vals) and length(vals) in 1..256 do
    Enum.all?(vals, &valid?("i64", &1, 0)) and Enum.uniq(vals) == vals
  end

  def type_spec?(%{"enum" => %{"repr" => "string", "values" => vals} = e} = m, _)
      when map_size(m) == 1 and map_size(e) == 2 and is_list(vals) and length(vals) in 1..256 do
    Enum.all?(vals, &valid?("string", &1, 0)) and Enum.uniq(vals) == vals
  end

  def type_spec?(%{"flags" => mask} = m, _)
      when map_size(m) == 1 and is_integer(mask) and mask >= 0 and
             mask <= 18_446_744_073_709_551_615,
      do: true

  def type_spec?(%{"variant" => cases} = m, depth)
      when map_size(m) == 1 and is_map(cases) and map_size(cases) in 1..64 do
    Enum.all?(cases, fn {tag, payload} ->
      is_binary(tag) and Regex.match?(@ident, tag) and type_spec?(payload, depth - 1)
    end)
  end

  def type_spec?(_, _), do: false

  defp valid?(_, _, depth) when depth < 0, do: false
  defp valid?("unit", nil, _), do: true
  defp valid?("boolean", v, _), do: is_boolean(v)

  defp valid?("f32", v, _) when is_float(v) do
    try do
      <<rounded::float-32>> = <<v::float-32>>
      is_float(rounded)
    rescue
      ArgumentError -> false
      MatchError -> false
    end
  end

  defp valid?("f64", v, _), do: is_float(v)
  defp valid?(%{"positive" => _, "max" => n}, v, _), do: is_integer(v) and v > 0 and v <= n
  defp valid?(%{"json_document" => repr}, v, depth), do: valid?(repr, v, depth)
  defp valid?("bytes", %Bytes{data: data}, _), do: is_binary(data)
  defp valid?("string", v, _), do: is_binary(v) and String.valid?(v)
  defp valid?("json", v, depth), do: json?(v, depth)
  defp valid?("dynamic", v, depth), do: dynamic?(v, depth)

  defp valid?(t, v, _) when is_binary(t) and is_map_key(@int_ranges, t) do
    {lo, hi} = Map.fetch!(@int_ranges, t)
    is_integer(v) and v >= lo and v <= hi
  end

  defp valid?(%{"handle" => kind}, %Handle{kind: kind} = handle, _),
    do: Handle.validate(handle) == :ok

  defp valid?(%{"option" => _}, nil, _), do: true
  defp valid?(%{"option" => inner}, v, depth), do: valid?(inner, v, depth - 1)

  defp valid?(%{"list" => elem}, v, depth) when is_list(v),
    do: Enum.all?(v, &valid?(elem, &1, depth - 1))

  defp valid?(%{"map" => val}, v, depth) when is_map(v) and not is_struct(v),
    do: Enum.all?(v, fn {k, item} -> valid?("string", k, 0) and valid?(val, item, depth - 1) end)

  defp valid?(%{"tuple" => elems}, v, depth) when is_list(v) and length(v) == length(elems),
    do: Enum.zip_with(elems, v, &valid?(&1, &2, depth - 1)) |> Enum.all?()

  defp valid?(%{"record" => fields}, v, depth) when is_map(v) and not is_struct(v) do
    Enum.reduce_while(fields, v, fn %{"name" => k, "type" => t, "required" => req}, left ->
      case Map.fetch(left, k) do
        :error ->
          if req, do: {:halt, :error}, else: {:cont, left}

        {:ok, item} ->
          if valid?(t, item, depth - 1), do: {:cont, Map.delete(left, k)}, else: {:halt, :error}
      end
    end) == %{}
  end

  defp valid?(%{"enum" => %{"repr" => repr, "values" => vals}}, v, _),
    do: valid?(repr, v, 0) and v in vals

  defp valid?(%{"flags" => mask}, v, _),
    do: valid?("u64", v, 0) and (v &&& bnot(mask)) == 0

  defp valid?(%{"variant" => cases}, %{"tag" => tag, "value" => payload} = v, depth)
       when map_size(v) == 2 and is_binary(tag) do
    case Map.fetch(cases, tag) do
      {:ok, payload_type} -> valid?(payload_type, payload, depth - 1)
      :error -> false
    end
  end

  defp valid?(_, _, _), do: false

  defp json?(_, depth) when depth < 0, do: false
  defp json?(v, depth) when is_list(v), do: Enum.all?(v, &json?(&1, depth - 1))

  defp json?(v, depth) when is_map(v) and not is_struct(v),
    do: Enum.all?(v, fn {k, x} -> valid?("string", k, 0) and json?(x, depth - 1) end)

  defp json?(v, _),
    do: is_nil(v) or is_boolean(v) or is_float(v) or valid?("i64", v, 0) or valid?("string", v, 0)

  defp dynamic?(value, depth), do: dynamic_budget(value, depth, {10_000, 1_048_576}) != :error

  defp dynamic_budget(_, _, :error), do: :error
  defp dynamic_budget(_, d, {nodes, _}) when d < 0 or nodes <= 0, do: :error

  defp dynamic_budget(value, d, {nodes, bytes}) do
    remaining = {nodes - 1, bytes}

    cond do
      is_list(value) ->
        children(value, d, remaining)

      is_map(value) and not is_struct(value) ->
        children(value, d, remaining)

      is_nil(value) ->
        remaining

      is_boolean(value) ->
        charge(remaining, 1)

      is_float(value) or valid?("i64", value, 0) ->
        charge(remaining, 8)

      match?(%Bytes{data: data} when is_binary(data), value) ->
        charge(remaining, byte_size(value.data))

      is_binary(value) and byte_size(value) <= bytes and String.valid?(value) ->
        charge(remaining, byte_size(value))

      true ->
        :error
    end
  end

  defp children(container, d, budget) do
    Enum.reduce_while(container, budget, fn item, acc ->
      result =
        case item do
          {key, value} when is_map(container) and is_binary(key) ->
            dynamic_budget(value, d - 1, dynamic_budget(key, d, acc))

          _ when is_list(container) ->
            dynamic_budget(item, d - 1, acc)

          _ ->
            :error
        end

      if result == :error, do: {:halt, :error}, else: {:cont, result}
    end)
  end

  defp charge({nodes, bytes}, size) when bytes >= size, do: {nodes, bytes - size}
  defp charge(_, _), do: :error
end
