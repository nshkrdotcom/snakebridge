defmodule SnakeBridge.Linked do
  @moduledoc "Operations exposed by the linked guest profile."
  @behaviour Snakepit.Core.Definition
  alias Snakepit.Core.{Error, Handle, Operation, Value.Bytes}
  @impl true
  def lower(%{spec: spec, ref: ref}, slots, scoped) do
    with true <- supported?(spec) and is_map(slots),
         true <-
           scoped or
             (spec["output"] != "handle" and
                not Enum.any?(spec["parameters"], &(&1["type"] == "handle"))),
         true <- parameters?(slots, spec["parameters"]) do
      payload = %Operation.Slots{values: slots}

      {:ok,
       %Operation{ref: ref, namespace: spec["language"], name: spec["name"], payload: payload}}
    else
      _ -> {:error, Error.new(:invalid_arguments)}
    end
  end

  defp parameters?(values, rules) do
    Enum.reduce_while(rules, values, fn rule, left ->
      case Map.fetch(left, rule["name"]) do
        :error ->
          if rule["required"], do: {:halt, :error}, else: {:cont, left}

        {:ok, value} ->
          if parameter?(rule, value),
            do: {:cont, Map.delete(left, rule["name"])},
            else: {:halt, :error}
      end
    end) == %{}
  end

  defp parameter?(%{"nullable" => true}, nil), do: true
  defp parameter?(%{"min" => lo, "max" => hi}, v), do: is_integer(v) and v >= lo and v <= hi
  defp parameter?(rule, v), do: valid(rule["type"], v)

  @impl true
  def validate_result(%{spec: spec}, v),
    do: if(supported?(spec) and valid(spec["output"], v), do: :ok, else: :error)

  @doc false
  @types ~w(i64 boolean float bytes string list handle json)
  def supported?(%{
        "keywords" => keys,
        "parameters" => rules,
        "output" => output,
        "language" => lang
      })
      when is_list(rules) and length(rules) <= 64 and is_list(keys) and length(keys) <= 64 and
             lang in ["python", "rust"] do
    Enum.all?(rules, &rule?/1) and
      Enum.uniq_by(rules, & &1["name"]) == rules and
      (keys == [] or (lang == "python" and Enum.all?(rules, &(&1["type"] in @types)))) and
      Enum.filter(Enum.map(rules, & &1["name"]), &(&1 in keys)) == keys and
      Enum.all?(rules, &(&1["required"] or &1["name"] in keys)) and
      types?(rules, output, lang)
  end

  def supported?(_), do: false

  defp rule?(%{"name" => name, "type" => t, "required" => req} = r)
       when is_binary(name) and is_boolean(req) do
    Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, name) and
      case r do
        %{"min" => lo, "max" => hi, "nullable" => n} when map_size(r) == 6 ->
          t == "i64" and is_boolean(n) and valid(t, lo) and valid(t, hi) and lo <= hi

        _ ->
          req and map_size(r) == 3
      end
  end

  defp rule?(_), do: false

  defp types?([%{"type" => "raster"}], "json", _), do: true

  defp types?([%{"type" => "raster"} | rect], "bytes", _) do
    Enum.map(rect, & &1["name"]) == ~w(x y width height) and
      Enum.all?(rect, &(&1["required"] and &1["nullable"] == false))
  end

  defp types?([%{"type" => "reader"}], "bytes", "python"), do: true
  defp types?([%{"type" => "json_bytes"}], "json", "python"), do: true
  defp types?([%{"type" => "bmp"}], "list", _), do: true

  defp types?(rules, out, _) do
    out in @types and
      Enum.all?(rules, fn rule ->
        t = rule["type"]
        t in @types and (t != "handle" or (length(rules) == 1 and out != "handle"))
      end)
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
