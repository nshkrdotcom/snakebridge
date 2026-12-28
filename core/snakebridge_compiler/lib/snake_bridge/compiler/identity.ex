defmodule SnakeBridge.Compiler.Identity do
  @moduledoc """
  Library origin, upstream item and explicit projection name an operation.
  The interface pins boundary semantics. The binding pins ABI and lowering. Public
  spelling, documentation, export set, artifact and deployment remain separate.
  Unresolved origins are local development identities; not publication identities.
  """
  alias SnakeBridge.Compiler.{LoweringPlan, Schema}
  def valid_origin?(nil), do: true

  def valid_origin?(family) when is_binary(family),
    do: byte_size(family) in 1..512 and String.valid?(family) and String.trim(family) != ""

  def valid_origin?(_), do: false

  def reconcile_origin(recorded, supplied) do
    if valid_origin?(supplied) and (is_nil(recorded) or recorded == supplied),
      do: :ok,
      else: {:error, :invalid_or_conflicting_origin}
  end

  def origin(language, supplied, fallback) do
    if is_binary(supplied) and byte_size(supplied) in 1..512 and String.valid?(supplied),
      do: %{status: :declared, family: supplied},
      else: %{status: :unresolved, family: Atom.to_string(language) <> ":" <> fallback}
  end

  # Operation, interface and binding IDs use this versioned semantic projection. The compiler
  # issues all three strings. Guest SDKs compare them as opaque bytes.
  def encoding, do: "snakebridge.semantic/1"

  # Every direct binding has a scoped origin. Only a separately qualified
  # equivalence declaration may choose a shared, language-neutral contract.
  def operation(ir) do
    {origin, item, projection, kind, semantic} =
      case ir.equivalence do
        nil -> {{:native, ir.language, ir.origin}, ir.item, ir.projection, ir.kind, ir.semantic}
        eq -> {{:shared, eq.family}, eq.item, eq.projection, eq.kind, eq.semantic}
      end

    op = fingerprint({"snakebridge.operation/3", origin, item, projection, kind})
    schema = Schema.projection(semantic)
    iface = fingerprint({"snakebridge.interface/4", op, schema})

    binding =
      fingerprint(
        {"snakebridge.binding/1", op, iface, ir.language, ir.abi, ir.origin, ir.item,
         ir.projection, ir.kind, ir.semantic, LoweringPlan.to_canonical_map(ir.lowering)}
      )

    %{operation_id: op, interface_id: iface, binding_id: binding}
  end

  @doc false
  def sort_key(term), do: IO.iodata_to_binary(encode(term))

  defp fingerprint(projection) do
    :crypto.hash(:sha256, [encoding(), 0, encode(projection)])
    |> Base.encode16(case: :lower)
  end

  # The closed semantic vocabulary is supplied by validated projections.
  # Never fall back to inspect/1, host struct names or arbitrary term encoding.
  defp encode(atom) when is_atom(atom), do: field(?a, Atom.to_string(atom))
  defp encode(text) when is_binary(text), do: field(?b, text)
  defp encode(n) when is_integer(n), do: field(?i, Integer.to_string(n))
  defp encode(n) when is_float(n), do: field(?f, <<n::float-big-64>>)
  defp encode(tuple) when is_tuple(tuple), do: sequence(?t, Tuple.to_list(tuple))
  defp encode(list) when is_list(list), do: sequence(?l, list)

  defp encode(map) when is_map(map) and not is_struct(map) do
    pairs = Enum.map(map, fn {k, v} -> {IO.iodata_to_binary(encode(k)), encode(v)} end)

    [
      <<?m, map_size(map)::unsigned-big-64>>,
      Enum.map(Enum.sort_by(pairs, &elem(&1, 0)), fn {k, v} -> [k, v] end)
    ]
  end

  defp field(tag, data), do: [<<tag, byte_size(data)::unsigned-big-64>>, data]

  defp sequence(tag, items),
    do: [<<tag, length(items)::unsigned-big-64>>, Enum.map(items, &encode/1)]

  @doc false
  # Private build snapshot only. Neither an ABI nor a deployment approval.
  def digest(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  # This build-only encoder owns portable identity. Runtime checks emitted bytes.
  def ordered_json(value), do: IO.iodata_to_binary(json(value))

  defp json(value) when is_map(value),
    do: [
      "{",
      value
      |> Enum.sort_by(&to_string(elem(&1, 0)))
      |> Enum.map(fn {key, item} -> [JSON.encode!(to_string(key)), ":", json(item)] end)
      |> Enum.intersperse(","),
      "}"
    ]

  defp json(value) when is_list(value),
    do: ["[", Enum.intersperse(Enum.map(value, &json/1), ","), "]"]

  defp json(value), do: JSON.encode!(value)
end
