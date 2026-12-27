defmodule SnakeBridge.Linked do
  @moduledoc "Operations exposed by the linked guest profile."
  @behaviour Snakepit.Core.Definition
  alias Snakepit.Core.{Error, Handle, Operation, Value.Bytes}
  @impl true
  def lower(%{spec: spec, ref: ref}, slots, scoped) do
    key = spec["slot"]

    with true <- supported?(spec) and is_map(slots),
         {:ok, value} <- Map.fetch(slots, key),
         true <- valid(spec["input"], value),
         true <- scoped or "handle" not in [spec["input"], spec["output"]],
         true <- parameters?(Map.delete(slots, key), spec["parameters"]) do
      payload = %Operation.Slots{values: slots}

      {:ok,
       %Operation{ref: ref, namespace: spec["language"], name: spec["name"], payload: payload}}
    else
      _ -> {:error, Error.new(:invalid_arguments)}
    end
  end

  defp parameters?(values, rules) do
    Enum.all?(rules, &(not &1["required"] or Map.has_key?(values, &1["name"]))) and
      Enum.all?(values, fn {name, value} ->
        case Enum.find(rules, &(&1["name"] == name)) do
          nil ->
            false

          rule ->
            (is_nil(value) and rule["nullable"]) or
              (is_integer(value) and value >= rule["min"] and value <= rule["max"])
        end
      end)
  end

  @impl true
  def validate_result(%{spec: spec}, v),
    do: if(supported?(spec) and valid(spec["output"], v), do: :ok, else: :error)

  @doc false
  def supported?(%{"slot" => slot, "parameters" => rules} = spec) when is_list(rules) do
    id = fn key -> is_binary(key) and Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, key) end

    length(rules) < 64 and id.(slot) and
      (rules == [] or spec["input"] == "raster" or
         (spec["language"] == "python" and
            spec["input"] not in ["reader", "bmp", "handle", "json_bytes"])) and
      Enum.all?(rules, fn
        %{"name" => key, "nullable" => nullable, "min" => low, "max" => high} = r ->
          map_size(r) == 5 and is_boolean(r["required"]) and id.(key) and is_boolean(nullable) and
            is_integer(low) and
            is_integer(high) and low <= high

        _ ->
          false
      end) and
      types?(spec) and
      length(Enum.uniq([slot | Enum.map(rules, & &1["name"])])) == length(rules) + 1
  end

  def supported?(_), do: false

  defp types?(%{"input" => "raster", "output" => "json", "parameters" => []}), do: true

  defp types?(%{"input" => "raster", "output" => "bytes", "parameters" => rules}),
    do:
      Enum.map(rules, & &1["name"]) == ~w(x y width height) and
        Enum.all?(rules, &(&1["required"] == true and &1["nullable"] == false))

  defp types?(%{"language" => "python", "input" => kind, "output" => "bytes"})
       when kind == "reader", do: true

  defp types?(%{"language" => "python", "input" => "json_bytes", "output" => "json"}), do: true

  defp types?(%{"language" => language, "input" => "bmp", "output" => "list"})
       when language in ["rust", "python"], do: true

  defp types?(spec) do
    types = ~w(i64 boolean float bytes string list handle json)

    spec["input"] in types and spec["output"] in types and
      not (spec["input"] == "handle" and spec["output"] == "handle")
  end

  defp valid("i64", v),
    do: is_integer(v) and v in -9_223_372_036_854_775_808..9_223_372_036_854_775_807

  defp valid("handle", %Handle{kind: "buffer"} = handle),
    do: Handle.validate(handle) == :ok

  defp valid("boolean", v), do: is_boolean(v)
  defp valid("float", v), do: is_float(v)

  defp valid(kind, %Bytes{data: data}) when kind in ["json_bytes", "reader"],
    do: is_binary(data)

  # Admit only complete, uncompressed 24-bit BMPs. Bound dimensions before
  # either library sees a header or allocates decoder state.
  defp valid("bmp", %Bytes{
         data:
           <<"BM", size::little-32, 0::32, 54::little-32, 40::little-32, w::little-32,
             h::little-32, 1::little-16, 24::little-16, 0::32, _::binary-size(12), 0::64,
             pixels::binary>>
       }) do
    w in 1..4096 and h in 1..4096 and size == 54 + byte_size(pixels) and
      byte_size(pixels) == div(3 * w + 3, 4) * 4 * h
  end

  defp valid("raster", %Bytes{data: data}), do: is_binary(data)
  defp valid("bytes", %Bytes{data: data}), do: is_binary(data)
  defp valid("string", v), do: is_binary(v) and String.valid?(v)
  defp valid("list", v), do: is_list(v) and Enum.all?(v, &valid("i64", &1))
  defp valid("json", v), do: json?(v, 32)
  defp valid(_, _), do: false
  defp json?(_, depth) when depth < 0, do: false
  defp json?(v, depth) when is_list(v), do: Enum.all?(v, &json?(&1, depth - 1))

  defp json?(v, depth) when is_map(v) and not is_struct(v),
    do: Enum.all?(v, fn {k, x} -> valid("string", k) and json?(x, depth - 1) end)

  defp json?(v, _),
    do: is_nil(v) or is_boolean(v) or is_float(v) or valid("i64", v) or valid("string", v)
end
