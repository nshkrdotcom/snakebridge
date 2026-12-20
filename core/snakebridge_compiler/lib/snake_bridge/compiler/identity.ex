defmodule SnakeBridge.Compiler.Identity do
  @moduledoc """
  Library origin, upstream item and explicit projection name an operation.
  Only its boundary semantics and language ABI identify an interface. Public
  spelling, documentation, export set, artifact and deployment remain separate.
  Unresolved origins are local development identities; not publication identities.
  """
  def valid_origin?(nil), do: true
  def valid_origin?(family) when is_binary(family),
    do: byte_size(family) in 1..512 and String.valid?(family) and String.trim(family) != ""
  def valid_origin?(_), do: false

  def reconcile_origin(recorded, supplied) do
    if valid_origin?(supplied) and (is_nil(recorded) or recorded == supplied),
      do: :ok, else: {:error, :invalid_or_conflicting_origin}
  end

  def origin(language, supplied, fallback) do
    if is_binary(supplied) and byte_size(supplied) in 1..512 and String.valid?(supplied),
      do: %{status: :declared, family: supplied},
      else: %{status: :unresolved, family: Atom.to_string(language) <> ":" <> fallback}
  end

  # Only callable IDs use this versioned semantic projection. The compiler
  # issues both strings. Guest SDKs compare them as opaque bytes.
  def encoding, do: "snakebridge.semantic/1"

  def operation(ir) do
    operation = fingerprint({"snakebridge.operation/2", ir.language, ir.origin, ir.item, ir.projection, ir.kind})
    interface = fingerprint({"snakebridge.interface/2", operation, ir.abi, ir.semantic})
    %{operation_id: operation, interface_id: interface}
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
    [<<?m, map_size(map)::unsigned-big-64>>,
     Enum.map(Enum.sort_by(pairs, &elem(&1, 0)), fn {k, v} -> [k, v] end)]
  end
  defp field(tag, data), do: [<<tag, byte_size(data)::unsigned-big-64>>, data]
  defp sequence(tag, items), do: [<<tag, length(items)::unsigned-big-64>>, Enum.map(items, &encode/1)]

  @doc false
  # Private build snapshot only. Neither an ABI nor a deployment approval.
  def digest(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
