defmodule SnakeBridge.Compiler.DiscoveryIR do
  @moduledoc """
  Stage 1 of the unified 3-stage IR: lossless, language-native observed facts.

  Captures exact upstream provenance, canonical item identity (5-layer Rust
  identity or Python final_target), public importable routes, receiver/parameter
  shapes, overload sets, generic bounds, and per-item CaptureLoss diagnostics
  without forcing lossy cross-language normalization.
  """

  defmodule CaptureLoss do
    @moduledoc "Machine-readable reason why an observed item cannot be lowered directly."
    @enforce_keys [:reason]
    defstruct [:reason, detail: nil, span: nil]

    @type t :: %__MODULE__{
            reason: atom() | String.t(),
            detail: String.t() | nil,
            span: map() | nil
          }

    def to_map(%__MODULE__{} = loss) do
      %{
        "reason" => to_string(loss.reason),
        "detail" => loss.detail,
        "span" => loss.span
      }
    end
  end

  defmodule RustIdentity do
    @moduledoc """
    5-layer canonical Rust identity separating:
    1. Package origin (Cargo PackageId: source, name, version)
    2. Defining item (package_origin, target, canonical_def_path, kind/impl)
    3. Build-configured item (defining_item, target_triple, features, cfg_hash, rustc_version)
    4. Public route (exposing package/route -> defining_item)
    5. Compiled binding (build_configured_item + rmeta/lockfile link unit)
    """
    @enforce_keys [:package_origin, :defining_item]
    defstruct [
      :package_origin,
      :defining_item,
      build_config: nil,
      public_routes: [],
      rmeta_hash: nil
    ]

    @type t :: %__MODULE__{
            package_origin: map(),
            defining_item: map(),
            build_config: map() | nil,
            public_routes: [map()],
            rmeta_hash: String.t() | nil
          }

    def from_map(
          %{
            "package_origin" => pkg,
            "defining_item" => def_item
          } = raw
        )
        when is_map(pkg) and is_map(def_item) do
      %__MODULE__{
        package_origin: pkg,
        defining_item: def_item,
        build_config: raw["build_config"],
        public_routes: List.wrap(raw["public_routes"]),
        rmeta_hash: raw["rmeta_hash"]
      }
    end

    def from_map(_), do: nil

    @doc "Canonical plain map participating in deterministic binding identity."
    def canonical(%__MODULE__{} = id) do
      %{
        package_origin: %{
          package_id: id.package_origin["package_id"],
          source: id.package_origin["source"],
          name: id.package_origin["name"],
          version: id.package_origin["version"]
        },
        defining_item: %{
          target_kind: id.defining_item["target_kind"],
          target_name: id.defining_item["target_name"],
          canonical_path: id.defining_item["canonical_path"],
          kind: id.defining_item["kind"],
          impl_owner: id.defining_item["impl_owner"],
          impl_trait: id.defining_item["impl_trait"]
        },
        build_config:
          if is_map(id.build_config) do
            %{
              target_triple: id.build_config["target_triple"],
              features: Enum.sort(List.wrap(id.build_config["features"])),
              cfg_hash: id.build_config["cfg_hash"],
              rustc_version: id.build_config["rustc_version"]
            }
          end,
        rmeta_hash: id.rmeta_hash
      }
    end
  end

  defmodule Item do
    @moduledoc "One discovered foreign symbol with lossless provenance and eligibility."
    @enforce_keys [:language, :canonical_item, :public_routes, :provenance, :eligibility]
    defstruct [
      :language,
      :canonical_item,
      :public_routes,
      :provenance,
      :eligibility,
      receiver: nil,
      parameters: [],
      return_type_raw: nil,
      overloads: [],
      generics: [],
      loss_reasons: [],
      doc: "",
      raw: %{}
    ]

    @type eligibility :: :direct | :needs_declaration | :needs_handle | :unsupported
    @type provenance ::
            :static_ast
            | :pyi_stub
            | :typeshed
            | :dynamic_inspection
            | :rustdoc_json
            | :recorded

    @type t :: %__MODULE__{
            language: :python | :rust,
            canonical_item: term(),
            public_routes: [String.t() | [String.t()]],
            provenance: provenance(),
            eligibility: eligibility(),
            receiver: map() | nil,
            parameters: [map()],
            return_type_raw: term(),
            overloads: [map()],
            generics: [map()],
            loss_reasons: [CaptureLoss.t()],
            doc: String.t(),
            raw: map()
          }
  end

  @doc "Build a lossless DiscoveryIR.Item from a rustdoc/observer item map."
  def from_rust_item(route, item, resolution \\ %{}) when is_map(item) do
    rust_id = RustIdentity.from_map(item["rust_identity"])

    canonical =
      if rust_id do
        RustIdentity.canonical(rust_id)
      else
        %{
          package_origin: %{
            package_id: resolution["package_id"],
            source: resolution["source"],
            name: resolution["package"],
            version: resolution["version"]
          },
          defining_item: %{
            canonical_path:
              case {item["declared_in"], item["declared_name"]} do
                {dirs, name} when is_list(dirs) and is_binary(name) -> dirs ++ [name]
                _ -> String.split(route, "::")
              end,
            kind: item["kind"] || "function",
            impl_owner: item["owner_name"],
            impl_trait: item["trait_name"]
          }
        }
      end

    losses =
      for raw <- List.wrap(item["loss_reasons"]) do
        case raw do
          %{"reason" => r} = m -> %CaptureLoss{reason: r, detail: m["detail"], span: m["span"]}
          r when is_binary(r) or is_atom(r) -> %CaptureLoss{reason: r}
        end
      end

    eligibility =
      case item["eligibility"] do
        "direct" -> :direct
        "needs_declaration" -> :needs_declaration
        "needs_handle" -> :needs_handle
        "unsupported" -> :unsupported
        _ -> infer_rust_eligibility(item)
      end

    %Item{
      language: :rust,
      canonical_item: canonical,
      public_routes:
        case item["public_routes"] do
          [_ | _] = routes -> routes
          _ -> [route]
        end,
      provenance:
        if(item["rust_identity"] != nil or item["provenance"] == "rustdoc_json",
          do: :rustdoc_json,
          else: :recorded
        ),
      eligibility: eligibility,
      receiver: item["receiver"],
      parameters: List.wrap(item["parameters"]),
      return_type_raw: item["result"],
      generics: List.wrap(item["generics"]),
      loss_reasons: losses,
      doc: item["doc"] || "",
      raw: item
    }
  end

  @doc "Build a lossless DiscoveryIR.Item from a Python griffe/mypy/observer item map."
  def from_python_item(route, item) when is_map(item) do
    provenance =
      case item["discovery_source"] || get_in(item, ["provenance", "source"]) do
        "static_ast" -> :static_ast
        "pyi_stub" -> :pyi_stub
        "typeshed" -> :typeshed
        "dynamic_inspection" -> :dynamic_inspection
        "runtime" -> :dynamic_inspection
        _ -> :recorded
      end

    canonical =
      case item["final_target"] || item["origin"] do
        [_ | _] = target -> target
        target when is_binary(target) -> String.split(target, ".")
        _ -> route
      end

    losses =
      for raw <- List.wrap(item["loss_reasons"]) do
        case raw do
          %{"reason" => r} = m -> %CaptureLoss{reason: r, detail: m["detail"], span: m["span"]}
          r when is_binary(r) or is_atom(r) -> %CaptureLoss{reason: r}
        end
      end

    eligibility =
      case item["eligibility"] do
        "direct" -> :direct
        "needs_declaration" -> :needs_declaration
        "needs_handle" -> :needs_handle
        "unsupported" -> :unsupported
        _ -> infer_python_eligibility(item)
      end

    %Item{
      language: :python,
      canonical_item: canonical,
      public_routes: [route],
      provenance: provenance,
      eligibility: eligibility,
      receiver: item["receiver"],
      parameters:
        case item["signatures"] do
          [%{"parameters" => params} | _] when is_list(params) -> params
          _ -> []
        end,
      return_type_raw:
        case item["signatures"] do
          [%{"returns" => ret} | _] -> ret
          _ -> "unknown"
        end,
      overloads: List.wrap(item["overloads"]),
      loss_reasons: losses,
      doc: item["doc"] || "",
      raw: item
    }
  end

  defp infer_rust_eligibility(item) do
    cond do
      item["restricted"] == true -> :unsupported
      item["generic"] == true -> :needs_declaration
      item["owner_name"] != nil -> :needs_handle
      true -> :direct
    end
  end

  defp infer_python_eligibility(item) do
    cond do
      item["activity"] in ["async", "stream"] -> :unsupported
      item["kind"] in ["method", "attr", "set_attr"] -> :needs_handle
      item["overloads"] not in [nil, []] -> :needs_declaration
      true -> :direct
    end
  end
end
