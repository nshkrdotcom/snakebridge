defmodule SnakeBridge.Compiler.LoweringPlan do
  @moduledoc """
  Stage 3 of the unified 3-stage IR: target-specific ABI, codecs, dispatch
  metadata, and monomorphization/overload lowering plan.

  LoweringPlan accompanies SemanticIR to derive `binding_id` and drive
  deterministic Elixir + Rust/Python codegen without polluting semantic
  `interface_id`.
  """

  @enforce_keys [:abi]
  defstruct [
    :abi,
    adapter: nil,
    module: nil,
    path: nil,
    receiver: false,
    args: nil,
    result: nil,
    keywords: [],
    definition: nil,
    reader_default: nil,
    members: nil,
    steps: nil,
    monomorphization: nil,
    overload_dispatch: nil,
    signature: nil,
    rust_identity: nil
  ]

  @type t :: %__MODULE__{
          abi: String.t(),
          adapter: atom() | nil,
          module: String.t() | nil,
          path: String.t() | [String.t()] | nil,
          receiver: boolean() | map(),
          args: [term()] | nil,
          result: term(),
          keywords: [String.t()],
          definition: map() | nil,
          reader_default: String.t() | nil,
          members: map() | nil,
          steps: [map()] | nil,
          monomorphization: map() | nil,
          overload_dispatch: map() | nil,
          signature: term(),
          rust_identity: map() | nil
        }

  @doc "Build a canonical plain map for deterministic hashing in Identity (never hashes struct names)."
  def to_canonical_map(%__MODULE__{} = plan) do
    plan
    |> Map.from_struct()
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  def to_canonical_map(other), do: other
end
