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

  def operation(ir) do
    operation = digest({"snakebridge.operation/2", ir.language, ir.origin, ir.item, ir.projection, ir.kind})
    interface = digest({"snakebridge.interface/2", operation, ir.abi, ir.semantic})
    %{operation_id: operation, interface_id: interface}
  end

  def digest(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
