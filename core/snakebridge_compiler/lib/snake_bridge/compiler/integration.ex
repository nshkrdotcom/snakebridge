defmodule SnakeBridge.Compiler.Integration do
  @moduledoc """
  Design-only artifact shapes. Recipes supply version-scoped facts and selection
  rules, not authorization. A reusable semantic mapping is distinct from a
  domain facade. Each package owns its namespace; generated packages depend on
  canonical runtime/Core, not on observers, native builds, Full or one transport.
  Unknown origin, missing licensing or qualification must block publication.
  No package registry, artifact fetcher, signer or publisher is implemented here.
  """
  defmodule Recipe do
    @moduledoc "Build inputs for a generated integration."
    @enforce_keys [
      :library_origin,
      :resolution_scope,
      :selection,
      :specializations,
      :mappings,
      :facades,
      :unsupported,
      :provenance,
      :license
    ]
    defstruct @enforce_keys
  end

  defmodule PackageManifest do
    @moduledoc "Files and identity of a generated integration package."
    @enforce_keys [
      :namespace_owner,
      :library_origin,
      :operation_refs,
      :bindings,
      :public_api,
      :runtime_contract,
      :source_digest,
      :documentation_digest,
      :native_artifacts,
      :dependency_closures,
      :qualification,
      :provenance,
      :license
    ]
    defstruct @enforce_keys
  end

  @doc "Categorize contract change without conflating it with source or documentation changes."
  def semantic_diff(before, updated) when is_list(before) and is_list(updated) do
    old = MapSet.new(before)
    new = MapSet.new(updated)

    %{
      added: MapSet.difference(new, old) |> Enum.sort(),
      removed: MapSet.difference(old, new) |> Enum.sort(),
      unchanged: MapSet.intersection(old, new) |> Enum.sort()
    }
  end
end
