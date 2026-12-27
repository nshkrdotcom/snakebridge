defmodule SnakeBridge.Linked do
  @moduledoc "Operations exposed by the linked guest profile."
  @behaviour Snakepit.Core.Definition
  alias Snakepit.Core.{Error, Handle, Operation, Value.Bytes}
  @impl true
  def lower(%{spec: spec, ref: ref}, arg, scoped) do
    if supported?(spec) and valid(spec["input"], arg) and
         (scoped or "handle" not in [spec["input"], spec["output"]]) do
      {:ok, %Operation{ref: ref, namespace: spec["language"], name: spec["name"], payload: arg}}
    else
      {:error, Error.new(:invalid_arguments)}
    end
  end

  @impl true
  def validate_result(%{spec: spec}, v),
    do: if(supported?(spec) and valid(spec["output"], v), do: :ok, else: :error)

  @doc false
  def supported?(%{"language" => "python", "input" => kind, "output" => "bytes"})
      when kind in ["reader", "compression"], do: true

  def supported?(%{"language" => "python", "input" => "json_bytes", "output" => "json"}), do: true

  def supported?(%{"language" => language, "input" => "bmp", "output" => "list"})
      when language in ["rust", "python"], do: true

  def supported?(spec) do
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

  defp valid("compression", %{"data" => %Bytes{data: data}} = args) when is_binary(data) do
    Map.keys(args) -- ~w(data compresslevel mtime) == [] and
      Map.get(args, "compresslevel", 0) in 0..9 and
      (is_nil(args["mtime"]) or args["mtime"] in 0..4_294_967_295)
  end

  defp valid(kind, %Bytes{data: data}) when kind in ["json_bytes", "compression", "reader"],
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
