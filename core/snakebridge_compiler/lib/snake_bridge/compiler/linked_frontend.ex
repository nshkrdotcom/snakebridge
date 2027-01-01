defmodule SnakeBridge.Compiler.LinkedFrontend do
  @moduledoc """
  General Phase 3 lowering from DiscoveryIR observations to the closed
  SemanticIR + LoweringPlan named-slot ABI.

  Supports opaque handles, constructors, `&self`/`&mut self`/`self` methods,
  trait methods (`std::io::Write`), Crubit-style automatic bounded trait
  monomorphization, explicit author monomorphization, structured types,
  Python classes/methods/attributes, and CallBuilder-style optional parameters
  with zero per-library compiler branches.
  """
  @behaviour SnakeBridge.Compiler.Frontend
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{DiscoveryIR, LoweringPlan, RustType, SemanticIR, Static}

  def library(language, module, modules, policy \\ %{}) when language in [:python, :rust] do
    obs = %{
      "language" => language,
      "modules" => modules,
      "policy" => policy,
      "resolution" =>
        if(language == :rust,
          do:
            Enum.map(modules, fn m ->
              exports =
                for %{"source" => source, "name" => name, "reason" => reason} <-
                      m["unprojected_imports"] || [] do
                  %{
                    public_path: name && m["namespace"] <> "::" <> name,
                    source: source,
                    kind: "unknown",
                    reason: reason
                  }
                end

              Map.merge(m["resolution"], Map.take(m, ~w(namespace sources module_conditions)))
              |> Map.put("unresolved", exports)
            end),
          else:
            Enum.map(
              modules,
              &Map.take(&1, ~w(root environment interpreter_sha256 authoring_environment))
            )
        ),
      "coverage" =>
        if(language == :python,
          do: "module_linked",
          else: "public_namespace_and_named_crate_imports"
        )
    }

    %{
      language: language,
      module: module,
      observation: obs,
      frontend: %{language: language, module: __MODULE__, exports: [inventory: 2, emit: 3]}
    }
  end

  @impl true
  def inventory(%{"language" => language, "modules" => modules, "policy" => policy}, _) do
    planning =
      if language == :rust do
        Map.update(policy, :resources, %{}, &RustType.bind_resources(&1, modules))
      else
        policy
      end

    rows =
      modules
      |> Enum.flat_map(&candidates(language, &1, planning))
      |> Enum.group_by(& &1.route)
      |> Enum.map(fn
        {_, [row]} ->
          row

        {_, [row | _] = variants} ->
          %{
            row
            | projection: nil,
              reason: "ambiguous_declarations",
              provenance: Enum.map(variants, & &1.provenance)
          }
      end)

    routes = MapSet.new(rows, & &1.route)

    {overrides, conversions, scopes} = policy_validation_sets(language, policy)
    names = Enum.map(modules, &(&1["namespace"] || &1["root"]))

    rejected =
      for %{route: route, projection: nil, reason: reason} <- rows,
          Map.has_key?(conversions, route),
          do: "#{inspect(route)}: #{reason}"

    cond do
      scopes -- names != [] or
          not Enum.all?(overrides ++ Map.keys(conversions), &MapSet.member?(routes, &1)) ->
        {:error, :unknown_override}

      rejected != [] ->
        {:error, {:review_required, Enum.sort(rejected)}}

      true ->
        {:ok, rows}
    end
  end

  defp policy_validation_sets(:python, policy) do
    overrides =
      Map.keys(Map.get(policy, :readers, %{})) ++
        Map.keys(Map.get(policy, :keywords, %{})) ++
        Map.keys(Map.get(policy, :types, %{})) ++
        Map.keys(Map.get(policy, :rename, %{})) ++
        Map.get(policy, :consume, []) ++
        Map.get(policy, :documents, []) ++
        Map.get(policy, :ignore_variadic, [])

    conversions = Map.get(policy, :conversions, %{})
    scopes = Map.keys(Map.get(policy, :alternatives, %{}))
    {overrides, conversions, scopes}
  end

  defp policy_validation_sets(:rust, policy) do
    reserved = [:documents, :resources, :monomorphize, :rename, :allow_deprecated]
    route_rules = Map.drop(policy, reserved)
    monos = Map.get(policy, :monomorphize, %{})
    renames = Map.keys(Map.get(policy, :rename, %{}))
    allow_dep = if is_list(policy[:allow_deprecated]), do: policy[:allow_deprecated], else: []
    {Map.keys(monos) ++ renames ++ allow_dep ++ Map.get(policy, :documents, []), route_rules, []}
  end

  @impl true
  def emit(module, rows, id), do: Static.emit_plan(module, rows, id)

  # ---------------------------------------------------------------------------
  # Python discovery -> SemanticIR + LoweringPlan
  # ---------------------------------------------------------------------------

  @python_scalars %{
    "text" => "string",
    "integer" => "i64",
    "boolean" => "boolean",
    "str" => "string",
    "bytes" => "bytes",
    "int" => "i64",
    "bool" => "boolean",
    "float" => "f64",
    "None" => "unit"
  }

  defp candidates(
         :python,
         %{"root" => lib, "symbols" => symbols, "environment" => env, "failures" => failures} =
           observed,
         policy
       ) do
    %{"content_sha256" => digest} = Enum.find(env["modules"], &(&1["identity"] == [lib]))

    if failures != [],
      do: raise(ArgumentError, "incomplete observation of #{lib}: #{inspect(failures)}")

    static_items = get_in(observed, ["static_analysis", "griffe", "items"]) || %{}
    mypy_results = get_in(observed, ["static_analysis", "mypy_oracle", "results"]) || %{}

    stubtest_drifts =
      MapSet.new(
        get_in(observed, ["static_analysis", "stubtest", "drifts"]) || [],
        & &1["symbol"]
      )

    constants =
      for %{"kind" => "get", "identity" => [^lib, k], "integer" => n} <- symbols,
          into: %{},
          do: {k, n}

    resources = Map.get(policy, :resources, %{})
    consume_set = MapSet.new(Map.get(policy, :consume, []))

    known = MapSet.new(symbols, & &1["identity"])

    attributes =
      for {sym_path, %{"kind" => "attr"}} <- static_items,
          [owner, attr_name] <- [String.split(sym_path, ".")],
          not String.starts_with?(attr_name, "_"),
          path = [lib, owner, attr_name],
          not is_nil(lookup_py_resource(resources, lib, owner)),
          not MapSet.member?(known, path) do
        %{"identity" => path, "kind" => "attr", "origin" => [lib]}
      end

    for item <- symbols ++ attributes do
      route = item["identity"]
      rel_parts = tl(route)
      symbol_path = Enum.join(rel_parts, ".")

      default_name =
        rel_parts
        |> Enum.map_join("_", &Macro.underscore/1)

      name = Map.get(Map.get(policy, :rename, %{}), route, default_name)
      rules = get_in(policy, [:keywords, route]) || %{}

      griffe_item =
        Map.get(static_items, symbol_path) ||
          if(item["kind"] == "construct", do: Map.get(static_items, symbol_path <> ".__init__"))

      mypy_res = Map.get(mypy_results, "#{lib}.#{symbol_path}")

      item =
        if is_map(griffe_item) do
          item
          |> Map.put("final_target", griffe_item["final_target"])
          |> Map.put("discovery_source", griffe_item["discovery_source"])
          |> Map.put("overloads", griffe_item["overloads"] || [])
          |> Map.put("eligibility", griffe_item["eligibility"])
          |> Map.put("loss_reasons", griffe_item["loss_reasons"] || [])
        else
          item
        end

      discovered = DiscoveryIR.from_python_item(route, item)

      plan =
        plan_python_item(
          lib,
          rel_parts,
          route,
          discovered,
          griffe_item,
          mypy_res,
          stubtest_drifts,
          policy,
          rules,
          resources,
          consume_set,
          constants
        )

      plan = document(plan, route, policy)
      origin = List.first(item["origin"] || [lib])

      sources =
        for %{"identity" => [id]} = m <- env["modules"],
            id != lib,
            id == origin or m["origin"] == "native",
            into: %{},
            do: {id, m["content_sha256"]}

      if is_map(plan) and
           (digest == "unknown" or "unknown" in Map.values(sources) or
              (origin != lib and not Map.has_key?(sources, origin))),
         do: raise(ArgumentError, "unverified source for #{lib}.#{symbol_path}")

      build_python_row(lib, symbol_path, route, name, digest, discovered, plan, %{
        "sources" => sources
      })
    end
  end

  # ---------------------------------------------------------------------------
  # Rust discovery -> SemanticIR + LoweringPlan
  # ---------------------------------------------------------------------------

  defp candidates(
         :rust,
         %{"namespace" => ns, "source_sha256" => digest, "items" => items},
         policy
       ) do
    [lib | prefix] = String.split(ns, "::")
    resources = Map.get(policy, :resources, %{})
    monomorphs = Map.get(policy, :monomorphize, %{})
    renames = Map.get(policy, :rename, %{})

    Enum.map(items, fn item ->
      owner = item["owner_name"]
      parts = if owner, do: [owner, item["name"]], else: [item["name"]]
      symbol = Enum.join(prefix ++ parts, "::")
      route = lib <> "::" <> symbol
      default_name = Enum.map_join(parts, "_", &Macro.underscore/1)
      name = Map.get(renames, route, default_name)

      discovered = DiscoveryIR.from_rust_item(route, item)
      plan = plan_rust_item(lib, prefix, symbol, route, discovered, policy, resources, monomorphs)
      build_rust_row(lib, symbol, route, name, digest, discovered, document(plan, route, policy))
    end)
  end

  # ---------------------------------------------------------------------------
  # Python item planner
  # ---------------------------------------------------------------------------

  defp document(plan, route, policy) do
    if route in Map.get(policy, :documents, []) do
      case plan do
        %{parameters: [%{type: t, required: true} = p], output: "json"}
        when t in ["bytes", "string"] ->
          %{plan | parameters: [%{p | type: %{"json_document" => t}}]}

        _ ->
          "invalid_document_projection"
      end
    else
      plan
    end
  end

  defp plan_python_item(
         lib,
         rel_parts,
         route,
         %DiscoveryIR.Item{raw: item},
         griffe_item,
         mypy_res,
         stubtest_drifts,
         policy,
         rules,
         resources,
         consume_set,
         constants
       ) do
    symbol_path = Enum.join(rel_parts, ".")
    kind = item["kind"]

    cond do
      not valid_python_route?(lib, rel_parts) ->
        "unsupported_identifier"

      MapSet.member?(stubtest_drifts, "#{lib}.#{symbol_path}") ->
        "stub_runtime_drift"

      limit = get_in(policy, [:readers, route]) ->
        with true <- kind == "construct" and is_integer(limit) and limit in 1..1_048_576,
             [%{"parameters" => params}] <- item["signatures"],
             true <-
               Enum.any?(
                 params,
                 &(&1["name"] == "fileobj" and
                     &1["kind"] in ["positional_or_keyword", "keyword_only"])
               ) do
          %{
            call_kind: :call,
            parameters: [%{name: "fileobj", type: "bytes", required: true}],
            output: "bytes",
            members: %{"read_limit" => limit},
            overload_policy: :monomorphic
          }
        else
          _ -> "invalid_reader_projection"
        end

      # Unverified multi-overload stubs remain blocked; an explicit mypy-verified
      # monomorphic call projection may select a concrete overload safely.
      length(item["overloads"] || []) > 1 and not mypy_verified_overload?(mypy_res) ->
        "ambiguous_stub_overload"

      item["activity"] == "async" ->
        "unsupported_async_callable"

      item["activity"] == "stream" ->
        "unsupported_stream_callable"

      kind == "attr" and length(rel_parts) == 2 ->
        plan_python_attr(lib, rel_parts, route, item, griffe_item, mypy_res, policy, resources)

      kind in ["method", "class_method", "static_method"] and length(rel_parts) == 2 ->
        plan_python_method(
          lib,
          rel_parts,
          route,
          item,
          griffe_item,
          mypy_res,
          policy,
          rules,
          resources,
          consume_set,
          constants
        )

      kind == "construct" and length(rel_parts) == 1 ->
        plan_python_construct(
          lib,
          hd(rel_parts),
          route,
          item,
          griffe_item,
          mypy_res,
          policy,
          rules,
          resources,
          constants
        )

      kind == "call" and length(rel_parts) == 1 and item["activity"] == "sync" ->
        plan_python_call(
          lib,
          route,
          item,
          griffe_item,
          mypy_res,
          policy,
          rules,
          resources,
          constants,
          nil
        )

      kind in ["call", "method", "construct"] and item["signatures"] == "unknown" ->
        "uninspectable_signature"

      true ->
        "requires_supported_python_callable"
    end
  end

  defp mypy_verified_overload?(
         %{
           "ok" => true,
           "overload_policy" => "monomorphic",
           "revealed_normalized" => [_]
         } = mypy_res
       ) do
    not Enum.any?(mypy_res["warnings"] || [], &(&1["reason"] == "catchall_overload_fallback"))
  end

  defp mypy_verified_overload?(_), do: false

  defp valid_python_route?(lib, rel_parts) do
    Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\z/, lib) and
      rel_parts != [] and
      Enum.all?(rel_parts, &Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*\z/, &1))
  end

  defp lookup_py_resource(resources, lib, cls_name) do
    Map.get(resources, "#{lib}.#{cls_name}") || Map.get(resources, cls_name)
  end

  defp plan_python_attr(
         lib,
         [cls_name, _attr],
         route,
         item,
         griffe_item,
         mypy_res,
         policy,
         resources
       ) do
    res = lookup_py_resource(resources, lib, cls_name)
    hint = get_in(policy, [:types, route])

    hint_out =
      case hint do
        {[], out} -> out
        _ -> nil
      end

    case res do
      %{"kind" => rkind} ->
        preferences = get_in(policy, [:alternatives, lib]) || []

        live_out =
          python_type(item["returns"] || item["type"], preferences, resources, lib, cls_name)

        mypy_out =
          case mypy_res && mypy_res["revealed_normalized"] do
            [single] -> resolve_static_domain(single, preferences, resources, lib, cls_name)
            _ -> nil
          end

        griffe_out =
          resolve_static_domain(
            griffe_item && (griffe_item["returns_raw"] || griffe_item["type_raw"]),
            preferences,
            resources,
            lib,
            cls_name
          )

        stub_out = pick_more_specific(mypy_out, griffe_out)
        out = reconcile_three(live_out, stub_out, hint_out)

        cond do
          out == :conflict ->
            "conflicting_type_policy"

          valid_wire_type?(out) ->
            members =
              %{"receiver_type" => cls_name}
              |> maybe_put("finalizer", output_finalizer(out, resources))

            %{
              call_kind: :attr,
              parameters: [
                %{name: "self", type: %{"handle" => rkind}, required: true, mode: "borrow"}
              ],
              output: out,
              members: members,
              overload_policy: :monomorphic
            }

          true ->
            "unsupported_or_missing_type"
        end

      _ ->
        "requires_resource_declaration"
    end
  end

  defp plan_python_construct(
         lib,
         cls_name,
         route,
         item,
         griffe_item,
         mypy_res,
         policy,
         rules,
         resources,
         constants
       ) do
    res = lookup_py_resource(resources, lib, cls_name)

    with %{"kind" => rkind} <- res,
         %{"signatures" => [sig], "activity" => "sync"} <- item do
      if variadic_disallowed?(sig["parameters"], route, policy, rules, :construct) do
        "unsupported_variadic_parameters"
      else
        hint = get_in(policy, [:types, route])
        hint_in = if hint, do: List.wrap(elem(hint, 0)), else: nil

        case resolve_python_inputs(
               sig,
               griffe_item,
               mypy_res,
               hint_in,
               policy,
               lib,
               rules,
               constants,
               resources,
               cls_name
             ) do
          {:ok, fixed_params, opt_pos_params, opt_params, overload_policy} ->
            members =
              %{"receiver_type" => cls_name}
              |> maybe_put("finalizer", res["finalizer"])

            %{
              call_kind: :construct,
              parameters: fixed_params ++ opt_pos_params ++ opt_params,
              optional_positionals: Enum.map(opt_pos_params, & &1.name),
              output: %{"handle" => rkind},
              members: members,
              overload_policy: overload_policy
            }

          {:error, reason} ->
            reason
        end
      end
    else
      _ -> "requires_resource_declaration"
    end
  end

  defp plan_python_method(
         lib,
         [cls_name, _method],
         route,
         %{"kind" => kind, "activity" => "sync", "signatures" => [sig]} = item,
         griffe_item,
         mypy_res,
         policy,
         rules,
         resources,
         consume_set,
         constants
       ) do
    res = lookup_py_resource(resources, lib, cls_name)
    hint = get_in(policy, [:types, route])

    case {kind, res} do
      {static_kind, _} when static_kind in ["class_method", "static_method"] ->
        # The observed class-bound signature already excludes cls; a static
        # signature never has an instance receiver. Reuse the same reviewed
        # scalar/optional/conversion planner with the declaring Self context.
        case plan_python_call(
               lib,
               route,
               item,
               griffe_item,
               mypy_res,
               policy,
               rules,
               resources,
               constants,
               cls_name
             ) do
          plan when is_map(plan) ->
            Map.put(
              plan,
              :call_kind,
              if(static_kind == "class_method", do: :class_method, else: :static_method)
            )

          reason ->
            reason
        end

      {"method", %{"kind" => rkind}} ->
        if variadic_disallowed?(sig["parameters"], route, policy, rules, :method) do
          "unsupported_variadic_parameters"
        else
          hint_in = if hint, do: List.wrap(elem(hint, 0)), else: nil
          hint_out = if hint, do: elem(hint, 1), else: nil

          case resolve_python_inputs(
                 sig,
                 griffe_item,
                 mypy_res,
                 hint_in,
                 policy,
                 lib,
                 rules,
                 constants,
                 resources,
                 cls_name
               ) do
            {:ok, fixed_params, opt_pos_params, opt_params, overload_policy} ->
              out =
                resolve_python_output(
                  sig,
                  griffe_item,
                  mypy_res,
                  hint_out,
                  policy,
                  lib,
                  resources,
                  cls_name
                )

              cond do
                out == :conflict ->
                  "conflicting_type_policy"

                valid_wire_type?(out) ->
                  mode = if MapSet.member?(consume_set, route), do: "consume", else: "borrow"
                  recv = %{name: "self", type: %{"handle" => rkind}, required: true, mode: mode}

                  members =
                    %{"receiver_type" => cls_name}
                    |> maybe_put("finalizer", output_finalizer(out, resources))

                  %{
                    call_kind: :method,
                    parameters: [recv | fixed_params] ++ opt_pos_params ++ opt_params,
                    optional_positionals: Enum.map(opt_pos_params, & &1.name),
                    output: out,
                    members: members,
                    overload_policy: overload_policy
                  }

                true ->
                  "unsupported_or_missing_type"
              end

            {:error, reason} ->
              reason
          end
        end

      _ ->
        if is_nil(item["signatures"]) or item["signatures"] == "unknown",
          do: "requires_signature",
          else: "requires_resource_declaration"
    end
  end

  defp plan_python_method(_, _, _, _, _, _, _, _, _, _, _), do: "requires_sync_method"

  defp plan_python_call(
         lib,
         route,
         %{"signatures" => [sig]} = item,
         griffe_item,
         mypy_res,
         policy,
         rules,
         resources,
         constants,
         owner_cls
       ) do
    hint = get_in(policy, [:types, route])
    conversion = get_in(policy, [:conversions, route])
    preferences = get_in(policy, [:alternatives, lib]) || []

    if variadic_disallowed?(sig["parameters"], route, policy, rules, :call) do
      "unsupported_variadic_parameters"
    else
      case check_static_guardrails(griffe_item, mypy_res, sig, conversion, rules) do
        {:error, reason} ->
          reason

        {:ok, overload_policy} ->
          fixed = required_py_params(sig["parameters"])
          n = length(fixed)
          {hint_in, hint_out} = hint || {List.duplicate(nil, n), nil}
          hint_in = List.wrap(hint_in)

          cond do
            n > 64 or length(hint_in) != n ->
              "conflicting_type_policy"

            true ->
              g_params = (griffe_item && griffe_item["parameters"]) || []
              g_by_name = Map.new(g_params, &{&1["name"], &1})

              inputs =
                Enum.with_index(fixed, fn live_p, i ->
                  live = python_type(live_p["type"], preferences, resources, lib, owner_cls)
                  gp = Map.get(g_by_name, live_p["name"]) || Enum.at(g_params, i)
                  h = Enum.at(hint_in, i)

                  st =
                    resolve_static_input(
                      gp && gp["type_raw"],
                      h,
                      preferences,
                      resources,
                      lib,
                      owner_cls
                    )

                  reconcile_three(live, st, h)
                end)

              mypy_out =
                case mypy_res && mypy_res["revealed_normalized"] do
                  [single] ->
                    resolve_static_domain(single, preferences, resources, lib, owner_cls)

                  _ ->
                    nil
                end

              griffe_out =
                resolve_static_domain(
                  griffe_item && griffe_item["returns_raw"],
                  preferences,
                  resources,
                  lib,
                  owner_cls
                )

              stub_out = pick_more_specific(mypy_out, griffe_out)

              out =
                reconcile_three(
                  python_type(sig["returns"], preferences, resources, lib, owner_cls),
                  stub_out,
                  hint_out
                )

              {inputs, out} = apply_py_resource_conversion(conversion, inputs, out)

              cond do
                :conflict in [out | inputs] ->
                  "conflicting_type_policy"

                not Enum.all?([out | inputs], &valid_wire_type?/1) ->
                  "unsupported_or_missing_type"

                true ->
                  fixed_params =
                    Enum.zip_with(fixed, inputs, fn p, t ->
                      base = %{name: p["name"], type: t, required: true}

                      if match?(%{"handle" => _}, t),
                        do: Map.put(base, :mode, "borrow"),
                        else: base
                    end)

                  opt_pos_params =
                    discovered_py_optional_positionals(
                      sig,
                      griffe_item,
                      rules,
                      preferences,
                      resources,
                      lib,
                      owner_cls
                    )

                  opt_params = reviewed_py_options(item, griffe_item, rules, constants)
                  parameters = fixed_params ++ opt_pos_params ++ opt_params

                  members =
                    %{}
                    |> maybe_put("receiver_type", output_receiver_type(out, resources, lib))
                    |> maybe_put("finalizer", output_finalizer(out, resources))
                    |> case do
                      m when map_size(m) == 0 -> nil
                      m -> m
                    end

                  %{
                    call_kind: :call,
                    parameters: parameters,
                    optional_positionals: Enum.map(opt_pos_params, & &1.name),
                    output: out,
                    members: members,
                    overload_policy: overload_policy
                  }
              end
          end
      end
    end
  end

  defp plan_python_call(_, _, _, _, _, _, _, _, _, _), do: "requires_sync_module_function"

  defp apply_py_resource_conversion(:retain, ["bytes"], "bytes"),
    do: {["bytes"], %{"handle" => "buffer"}}

  defp apply_py_resource_conversion(_, inputs, out), do: {inputs, out}

  defp resolve_python_inputs(
         sig,
         griffe_item,
         mypy_res,
         hint_in,
         policy,
         lib,
         rules,
         constants,
         resources,
         owner_cls
       ) do
    preferences = get_in(policy, [:alternatives, lib]) || []
    fixed = required_py_params(sig["parameters"])
    n = length(fixed)
    hints = if hint_in, do: hint_in, else: List.duplicate(nil, n)

    if n > 64 or length(hints) != n do
      {:error, "conflicting_type_policy"}
    else
      g_params = (griffe_item && griffe_item["parameters"]) || []
      g_by_name = Map.new(g_params, &{&1["name"], &1})

      inputs =
        Enum.with_index(fixed, fn live_p, i ->
          live = python_type(live_p["type"], preferences, resources, lib, owner_cls)
          gp = Map.get(g_by_name, live_p["name"]) || Enum.at(g_params, i)
          h = Enum.at(hints, i)

          st =
            resolve_static_input(gp && gp["type_raw"], h, preferences, resources, lib, owner_cls)

          reconcile_three(live, st, h)
        end)

      cond do
        :conflict in inputs ->
          {:error, "conflicting_type_policy"}

        not Enum.all?(inputs, &valid_wire_type?/1) ->
          {:error, "unsupported_or_missing_type"}

        true ->
          fixed_params =
            Enum.zip_with(fixed, inputs, fn p, t ->
              base = %{name: p["name"], type: t, required: true}
              if match?(%{"handle" => _}, t), do: Map.put(base, :mode, "borrow"), else: base
            end)

          opt_pos_params =
            discovered_py_optional_positionals(
              sig,
              griffe_item,
              rules,
              preferences,
              resources,
              lib,
              owner_cls
            )

          opt_params =
            reviewed_py_options(%{"signatures" => [sig]}, griffe_item, rules, constants)

          overload_policy =
            case mypy_res && mypy_res["overload_policy"] do
              "unverified" -> :unverified
              "union_fallback" -> :union_fallback
              _ -> :monomorphic
            end

          {:ok, fixed_params, opt_pos_params, opt_params, overload_policy}
      end
    end
  end

  defp resolve_python_output(
         sig,
         griffe_item,
         mypy_res,
         hint_out,
         policy,
         lib,
         resources,
         owner_cls
       ) do
    preferences = get_in(policy, [:alternatives, lib]) || []

    mypy_out =
      case mypy_res && mypy_res["revealed_normalized"] do
        [single] -> resolve_static_domain(single, preferences, resources, lib, owner_cls)
        _ -> nil
      end

    griffe_out =
      resolve_static_domain(
        griffe_item && griffe_item["returns_raw"],
        preferences,
        resources,
        lib,
        owner_cls
      )

    stub_out = pick_more_specific(mypy_out, griffe_out)

    reconcile_three(
      python_type(sig["returns"], preferences, resources, lib, owner_cls),
      stub_out,
      hint_out
    )
  end

  defp pick_more_specific(a, b) do
    cond do
      a not in [nil, "dynamic"] -> a
      b not in [nil, "dynamic"] -> b
      true -> a || b
    end
  end

  defp output_finalizer(%{"handle" => kind}, resources) do
    Enum.find_value(resources, fn
      {_, %{"kind" => ^kind, "finalizer" => fin}} when is_binary(fin) -> fin
      _ -> nil
    end)
  end

  defp output_finalizer(%{"option" => inner}, resources), do: output_finalizer(inner, resources)
  defp output_finalizer(_, _), do: nil

  defp output_receiver_type(%{"handle" => kind}, resources, lib) do
    prefix = lib <> "."

    Enum.find_value(resources, fn
      {key, %{"kind" => ^kind}} ->
        cond do
          String.starts_with?(key, prefix) -> String.trim_leading(key, prefix)
          not String.contains?(key, ".") -> key
          true -> nil
        end

      _ ->
        nil
    end)
  end

  defp output_receiver_type(%{"option" => inner}, resources, lib),
    do: output_receiver_type(inner, resources, lib)

  defp output_receiver_type(_, _, _), do: nil

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)

  defp check_static_guardrails(nil, nil, _, _, _), do: {:ok, :monomorphic}

  defp check_static_guardrails(griffe, mypy, _sig, conversion, rules) do
    cond do
      is_map(mypy) and mypy["ok"] == false ->
        {:error, "conflicting_type_policy"}

      is_map(mypy) and
          Enum.any?(mypy["warnings"] || [], &(&1["reason"] == "catchall_overload_fallback")) ->
        {:error, "catchall_overload_fallback"}

      is_map(mypy) and mypy["overload_policy"] == "union_fallback" and is_nil(conversion) ->
        {:error, "ambiguous_stub_overload"}

      is_map(mypy) ->
        {:ok,
         case mypy["overload_policy"] do
           "unverified" -> :unverified
           "union_fallback" -> :union_fallback
           _ -> :monomorphic
         end}

      is_map(griffe) ->
        overloads = griffe["overloads"] || []

        if length(overloads) > 1 and is_nil(conversion) do
          {:error, "ambiguous_stub_overload"}
        else
          g_params = griffe["parameters"] || []
          g_by_name = Map.new(g_params, &{&1["name"], &1})

          if Enum.any?(Map.keys(rules), fn k ->
               case Map.fetch(g_by_name, k) do
                 {:ok, gp} -> not static_option_supported?(gp, rules[k])
                 :error -> false
               end
             end) do
            {:error, "conflicting_stub_signature"}
          else
            {:ok, :monomorphic}
          end
        end

      true ->
        {:ok, :monomorphic}
    end
  end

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

  defp fits_integer?(type, value) do
    case Map.fetch(@int_ranges, type) do
      {:ok, {lo, hi}} -> is_integer(value) and value in lo..hi
      :error -> false
    end
  end

  defp valid_wire_type?(t), do: valid_wire_type?(t, 32)

  defp valid_wire_type?(_, depth) when depth < 0, do: false
  defp valid_wire_type?(nil, _), do: false
  defp valid_wire_type?(:unsupported, _), do: false
  defp valid_wire_type?(:conflict, _), do: false

  defp valid_wire_type?(t, _) when is_binary(t),
    do: t in ~w(unit boolean i8 i16 i32 i64 u8 u16 u32 u64 f32 f64 string bytes json dynamic)

  defp valid_wire_type?(%{"handle" => kind} = m, _) when map_size(m) == 1,
    do: is_binary(kind) and Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, kind)

  defp valid_wire_type?(%{"json_document" => repr} = m, _) when map_size(m) == 1,
    do: repr in ["string", "bytes"]

  defp valid_wire_type?(%{"list" => elem} = m, d) when map_size(m) == 1,
    do: valid_wire_type?(elem, d - 1)

  defp valid_wire_type?(%{"map" => val} = m, d) when map_size(m) == 1,
    do: valid_wire_type?(val, d - 1)

  defp valid_wire_type?(%{"option" => inner} = m, d) when map_size(m) == 1,
    do: valid_wire_type?(inner, d - 1)

  defp valid_wire_type?(%{"tuple" => elems} = m, d)
       when map_size(m) == 1 and is_list(elems) and elems != [] and length(elems) <= 32,
       do: Enum.all?(elems, &valid_wire_type?(&1, d - 1))

  defp valid_wire_type?(%{"record" => fields} = m, d)
       when map_size(m) == 1 and is_list(fields) and fields != [] and length(fields) <= 64 do
    Enum.all?(fields, fn
      %{"name" => name, "type" => t, "required" => req} = f
      when map_size(f) == 3 and is_binary(name) and is_boolean(req) ->
        Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, name) and valid_wire_type?(t, d - 1)

      _ ->
        false
    end) and Enum.uniq_by(fields, & &1["name"]) == fields
  end

  defp valid_wire_type?(%{"enum" => %{"repr" => repr, "values" => values} = e} = m, _)
       when map_size(m) == 1 and map_size(e) == 2 and is_list(values) and length(values) in 1..256 do
    Enum.uniq(values) == values and
      case repr do
        "i64" -> Enum.all?(values, &fits_integer?("i64", &1))
        "string" -> Enum.all?(values, &(is_binary(&1) and String.valid?(&1)))
        _ -> false
      end
  end

  defp valid_wire_type?(%{"flags" => mask} = m, _) when map_size(m) == 1,
    do: fits_integer?("u64", mask)

  defp valid_wire_type?(%{"variant" => cases} = m, d)
       when map_size(m) == 1 and is_map(cases) and map_size(cases) in 1..64 do
    Enum.all?(cases, fn {k, v} ->
      is_binary(k) and Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, k) and
        valid_wire_type?(v, d - 1)
    end)
  end

  defp valid_wire_type?(_, _), do: false

  # Dynamic-by-default reconciliation:
  # - Explicit non-copyable refusals (`:unsupported`, e.g. Callable/Coroutine) remain blocked.
  # - Concrete static/live/hint evidence tightens the wire type; two distinct concrete types
  #   produce `:conflict` (`conflicting_type_policy`).
  # - Missing or `"dynamic"` (`Any`, untyped, broad copyable union) falls back cleanly to `"dynamic"`.
  defp reconcile_three(live, stub, hint) do
    cond do
      :unsupported in [live, stub] and is_nil(hint) ->
        :unsupported

      true ->
        concrete =
          [live, stub, hint]
          |> Enum.reject(&(&1 in [nil, :unsupported, "dynamic"]))
          |> Enum.uniq()

        case concrete do
          [type] -> type
          [] -> "dynamic"
          _ -> :conflict
        end
    end
  end

  defp python_type(nil, _, _, _, _), do: nil
  defp python_type("unknown", _, _, _, _), do: nil

  defp python_type(%{"kind" => "python", "identity" => [type]}, prefs, resources, lib, owner_cls),
    do: resolve_static_domain(type, prefs, resources, lib, owner_cls)

  defp python_type(type, _, _, _, _), do: Map.get(@python_scalars, type, nil)

  defp resolve_static_input(nil, _hint, _prefs, _resources, _lib, _owner_cls), do: nil
  defp resolve_static_input("unknown", _hint, _prefs, _resources, _lib, _owner_cls), do: nil

  defp resolve_static_input(raw, hint, preferences, resources, lib, owner_cls)
       when is_binary(raw) do
    arms = split_union_arms(raw)

    cond do
      Enum.any?(arms, &unbridgeable_py_annotation?/1) ->
        if is_nil(hint), do: :unsupported, else: hint

      not is_nil(hint) and Enum.any?(arms, &arm_accepts?(&1, hint)) ->
        hint

      length(arms) > 1 ->
        resolve_union_arms(arms, preferences, resources, lib, owner_cls)

      true ->
        resolve_static_domain(hd(arms), preferences, resources, lib, owner_cls)
    end
  end

  defp resolve_static_domain(nil, _, _, _, _), do: nil
  defp resolve_static_domain("unknown", _, _, _, _), do: nil

  defp resolve_static_domain(raw, preferences, resources, lib, owner_cls) when is_binary(raw) do
    trimmed = unwrap_py_quotes(String.trim(raw))
    arms = split_union_arms(trimmed)

    cond do
      length(arms) > 1 ->
        if Enum.any?(arms, &unbridgeable_py_annotation?/1) do
          :unsupported
        else
          resolve_union_arms(arms, preferences, resources, lib, owner_cls)
        end

      unbridgeable_py_annotation?(trimmed) ->
        :unsupported

      trimmed in ["Any", "typing.Any", "any"] ->
        if({"Any", "json"} in preferences, do: "json", else: "dynamic")

      trimmed in [
        "object",
        "builtins.object",
        "ReadableBuffer",
        "WriteableBuffer",
        "Buffer",
        "StrOrBytesPath",
        "SupportsIndex",
        "SupportsFloat",
        "_SupportsFloatOrIndex",
        "Sized"
      ] ->
        "dynamic"

      trimmed in ~w(string bytes boolean f64 i64 json unit dynamic i8 i16 i32 u8 u16 u32 u64 f32) ->
        trimmed

      Map.has_key?(@python_scalars, trimmed) ->
        Map.fetch!(@python_scalars, trimmed)

      trimmed in [
        "builtins.str",
        "builtins.bytes",
        "builtins.int",
        "builtins.bool",
        "builtins.float",
        "builtins.NoneType",
        "NoneType",
        "bytearray"
      ] ->
        case trimmed do
          "builtins.str" -> "string"
          "builtins.bytes" -> "bytes"
          "bytearray" -> "bytes"
          "builtins.int" -> "i64"
          "builtins.bool" -> "boolean"
          "builtins.float" -> "f64"
          _ -> "unit"
        end

      trimmed in ["Self", "typing.Self", "typing_extensions.Self"] ->
        case owner_cls && lookup_py_resource(resources, lib, owner_cls) do
          %{"kind" => kind} -> %{"handle" => kind}
          _ -> "dynamic"
        end

      match?({:ok, _}, resolve_py_container(trimmed, preferences, resources, lib, owner_cls)) ->
        {:ok, wire} = resolve_py_container(trimmed, preferences, resources, lib, owner_cls)
        wire

      match?({:ok, _}, lookup_py_resource_by_annotation(trimmed, resources, lib)) ->
        {:ok, kind} = lookup_py_resource_by_annotation(trimmed, resources, lib)
        %{"handle" => kind}

      type_var?(trimmed) ->
        "dynamic"

      true ->
        "dynamic"
    end
  end

  defp resolve_union_arms(arms, preferences, resources, lib, owner_cls) do
    pref_matches =
      Enum.uniq(
        for {arm, type} <- preferences,
            arm in arms,
            Map.get(@python_scalars, arm) == type or (arm == "Any" and type == "json"),
            do: type
      )

    non_none = Enum.reject(arms, &(&1 in ["None", "NoneType", "builtins.NoneType"]))

    cond do
      length(pref_matches) == 1 ->
        hd(pref_matches)

      length(non_none) == 1 and length(arms) > 1 ->
        case resolve_static_domain(hd(non_none), preferences, resources, lib, owner_cls) do
          :unsupported -> :unsupported
          "dynamic" -> "dynamic"
          "unit" -> "unit"
          %{"option" => _} = opt -> opt
          wire -> %{"option" => wire}
        end

      true ->
        "dynamic"
    end
  end

  defp resolve_py_container(raw, preferences, resources, lib, owner_cls) do
    case split_py_generic(raw) do
      {head, args} ->
        base = head |> String.split(".") |> List.last()

        cond do
          base in ["list", "List", "Sequence", "MutableSequence", "Iterable", "Collection"] and
              length(args) == 1 ->
            case resolve_static_domain(hd(args), preferences, resources, lib, owner_cls) do
              :unsupported -> {:ok, :unsupported}
              %{"handle" => _} -> {:ok, "dynamic"}
              wire -> {:ok, %{"list" => wire}}
            end

          base in ["dict", "Dict", "Mapping", "MutableMapping"] and length(args) == 2 ->
            [k_raw, v_raw] = args
            k_wire = resolve_static_domain(k_raw, preferences, resources, lib, owner_cls)
            v_wire = resolve_static_domain(v_raw, preferences, resources, lib, owner_cls)

            cond do
              k_wire == :unsupported or v_wire == :unsupported ->
                {:ok, :unsupported}

              k_wire == "string" and not match?(%{"handle" => _}, v_wire) ->
                {:ok, %{"map" => v_wire}}

              true ->
                {:ok, "dynamic"}
            end

          base in ["tuple", "Tuple"] and args != [] ->
            case args do
              [elem_raw, "..."] ->
                case resolve_static_domain(elem_raw, preferences, resources, lib, owner_cls) do
                  :unsupported -> {:ok, :unsupported}
                  %{"handle" => _} -> {:ok, "dynamic"}
                  wire -> {:ok, %{"list" => wire}}
                end

              elems ->
                wires =
                  Enum.map(
                    elems,
                    &resolve_static_domain(&1, preferences, resources, lib, owner_cls)
                  )

                cond do
                  :unsupported in wires -> {:ok, :unsupported}
                  Enum.any?(wires, &match?(%{"handle" => _}, &1)) -> {:ok, "dynamic"}
                  true -> {:ok, %{"tuple" => wires}}
                end
            end

          base in ["set", "Set", "frozenset", "FrozenSet"] ->
            {:ok, "dynamic"}

          true ->
            :error
        end

      :error ->
        :error
    end
  end

  defp split_py_generic(str) do
    case :binary.match(str, "[") do
      {idx, 1} ->
        if String.ends_with?(str, "]") do
          head = String.slice(str, 0, idx) |> String.trim()
          inner = String.slice(str, idx + 1, String.length(str) - idx - 2)
          {head, split_top_level(inner, ?,)}
        else
          :error
        end

      :nomatch ->
        :error
    end
  end

  defp lookup_py_resource_by_annotation(raw, resources, lib) when is_map(resources) do
    cleaned = unwrap_py_quotes(raw)
    short = cleaned |> String.split(".") |> List.last()

    cond do
      match?(%{"kind" => _}, Map.get(resources, cleaned)) ->
        {:ok, Map.get(resources, cleaned)["kind"]}

      match?(%{"kind" => _}, Map.get(resources, "#{lib}.#{cleaned}")) ->
        {:ok, Map.get(resources, "#{lib}.#{cleaned}")["kind"]}

      match?(%{"kind" => _}, Map.get(resources, "#{lib}.#{short}")) ->
        {:ok, Map.get(resources, "#{lib}.#{short}")["kind"]}

      true ->
        matches =
          for {key, %{"kind" => kind}} <- resources,
              List.last(String.split(key, ".")) == short,
              do: kind

        case Enum.uniq(matches) do
          [kind] -> {:ok, kind}
          _ -> :error
        end
    end
  end

  defp lookup_py_resource_by_annotation(_, _, _), do: :error

  defp unbridgeable_py_annotation?(raw) do
    trimmed = unwrap_py_quotes(String.trim(raw))

    base =
      case split_py_generic(trimmed) do
        {head, _} -> head |> String.split(".") |> List.last()
        :error -> trimmed |> String.split(".") |> List.last()
      end

    base in [
      "Callable",
      "Coroutine",
      "Awaitable",
      "AsyncIterator",
      "AsyncGenerator",
      "AsyncIterable",
      "Generator",
      "Iterator",
      "Type",
      "type"
    ]
  end

  defp unwrap_py_quotes(str) do
    cond do
      String.starts_with?(str, "\"") and String.ends_with?(str, "\"") and String.length(str) >= 2 ->
        String.slice(str, 1, String.length(str) - 2)

      String.starts_with?(str, "'") and String.ends_with?(str, "'") and String.length(str) >= 2 ->
        String.slice(str, 1, String.length(str) - 2)

      true ->
        str
    end
  end

  defp type_var?(name), do: Regex.match?(~r/\A_?[A-Z][0-9]*(_co|_contra)?\z/, name)

  defp split_union_arms(raw) do
    trimmed = unwrap_py_quotes(String.trim(raw))

    cond do
      Regex.match?(~r/\A(?:typing\.)?Optional\[(.+)\]\z/, trimmed) ->
        [_, inner] = Regex.run(~r/\A(?:typing\.)?Optional\[(.+)\]\z/, trimmed)
        split_union_arms(inner) ++ ["None"]

      Regex.match?(~r/\A(?:typing\.)?Union\[(.+)\]\z/, trimmed) ->
        [_, inner] = Regex.run(~r/\A(?:typing\.)?Union\[(.+)\]\z/, trimmed)
        split_top_level(inner, ?,) |> Enum.flat_map(&split_union_arms/1)

      true ->
        split_top_level(trimmed, ?|)
    end
  end

  defp split_top_level(text, sep) do
    {parts, acc, _depth} =
      text
      |> String.to_charlist()
      |> Enum.reduce({[], [], 0}, fn
        ch, {parts, acc, 0} when ch == sep ->
          {[acc |> Enum.reverse() |> List.to_string() |> String.trim() | parts], [], 0}

        ch, {parts, acc, d} when ch in [?[, ?(] ->
          {parts, [ch | acc], d + 1}

        ch, {parts, acc, d} when ch in [?], ?)] ->
          {parts, [ch | acc], max(d - 1, 0)}

        ch, {parts, acc, d} ->
          {parts, [ch | acc], d}
      end)

    [acc |> Enum.reverse() |> List.to_string() |> String.trim() | parts]
    |> Enum.reverse()
    |> Enum.reject(&(&1 == ""))
  end

  defp arm_accepts?(arm, type) do
    case {arm, type} do
      {"str", "string"} -> true
      {"bytes", "bytes"} -> true
      {"ReadableBuffer", "bytes"} -> true
      {"int", t} when t in ["i64", "boolean"] -> true
      {"SupportsIndex", "i64"} -> true
      {"bool", "boolean"} -> true
      {"float", t} when t in ["f64", "i64", "boolean"] -> true
      {"SupportsFloat", t} when t in ["f64", "i64", "boolean"] -> true
      {"_SupportsFloatOrIndex", t} when t in ["f64", "i64", "boolean"] -> true
      {"Sized", _} -> true
      {"Any", _} -> true
      {"None", "unit"} -> true
      {_, %{"handle" => _}} -> true
      {a, _} -> type_var?(a)
    end
  end

  defp static_option_supported?(%{"type_raw" => raw}, rule) when is_binary(raw) do
    cond do
      raw == "unknown" ->
        true

      is_map(rule) ->
        true

      true ->
        arms = split_union_arms(raw)
        int_ok = "int" in arms or "float" in arms
        null_ok = not match?([_, _, nil], rule) or "None" in arms
        int_ok and null_ok
    end
  end

  defp static_option_supported?(_, _), do: true

  defp variadic_disallowed?(params, route, policy, rules, call_kind) do
    has_var = Enum.any?(params, &(&1["kind"] in ["var_positional", "var_keyword"]))

    cond do
      not has_var ->
        false

      route not in Map.get(policy, :ignore_variadic, []) ->
        true

      call_kind == :call and required_py_params(params) == [] and rules == %{} ->
        true

      true ->
        false
    end
  end

  defp required_py_params(params) do
    for p <- params,
        p["kind"] not in ["var_positional", "var_keyword"],
        p["default"]["status"] == "missing",
        do: p
  end

  defp discovered_py_optional_positionals(
         sig,
         griffe_item,
         rules,
         preferences,
         resources,
         lib,
         owner_cls
       ) do
    g_params = (griffe_item && griffe_item["parameters"]) || []
    g_by_name = Map.new(g_params, &{&1["name"], &1})

    sig["parameters"]
    |> Enum.filter(fn p ->
      p["kind"] in ["positional_only", "positional_or_keyword"] and
        get_in(p, ["default", "status"]) in ["present_unknown", "literal"] and
        not Map.has_key?(rules, p["name"])
    end)
    |> Enum.reduce_while([], fn live_p, acc ->
      key = live_p["name"]
      live = python_type(live_p["type"], preferences, resources, lib, owner_cls)
      gp = Map.get(g_by_name, key)
      st = resolve_static_input(gp && gp["type_raw"], nil, preferences, resources, lib, owner_cls)
      wire = reconcile_three(live, st, nil)

      if valid_wire_type?(wire) and not match?(%{"handle" => _}, wire) do
        default_nil? =
          get_in(live_p, ["default", "status"]) == "literal" and
            is_nil(get_in(live_p, ["default", "value"]))

        {clean_type, opt_nil?} =
          case wire do
            %{"option" => inner} -> {inner, true}
            other -> {other, false}
          end

        param = %{
          name: key,
          type: clean_type,
          required: false,
          nullable: default_nil? or opt_nil?
        }

        {:cont, [param | acc]}
      else
        {:halt, acc}
      end
    end)
    |> Enum.reverse()
  end

  defp reviewed_py_options(_, _, rules, _) when rules == %{}, do: []

  defp reviewed_py_options(
         %{"signatures" => [%{"parameters" => params}]},
         griffe_item,
         rules,
         constants
       )
       when is_map(rules) and map_size(rules) < 64 do
    g_by_name = Map.new((griffe_item && griffe_item["parameters"]) || [], &{&1["name"], &1})

    options =
      for %{"name" => key, "kind" => kind, "default" => %{"status" => status}} <- params,
          kind in ["positional_or_keyword", "keyword_only"],
          status in ["present_unknown", "literal"],
          Map.has_key?(rules, key),
          static_option_supported?(Map.get(g_by_name, key), rules[key]) do
        build_py_option_rule(key, rules[key], constants)
      end

    if length(options) != map_size(rules), do: raise(ArgumentError, "unverified optional keyword")
    options
  end

  defp build_py_option_rule(key, %{"type" => type} = spec, _constants) do
    unless valid_wire_type?(type),
      do: raise(ArgumentError, "invalid keyword type #{inspect(type)} for #{key}")

    nullable = Map.get(spec, "nullable", false)

    unless is_boolean(nullable) and Map.keys(spec) -- ~w(type nullable min max) == [],
      do: raise(ArgumentError, "invalid nullable flag for #{key}")

    base = %{name: key, type: type, required: false, nullable: nullable}

    case spec do
      %{"min" => lo, "max" => hi} ->
        unless fits_integer?(type, lo) and fits_integer?(type, hi) and lo <= hi,
          do: raise(ArgumentError, "invalid bounds for #{key}")

        Map.merge(base, %{min: lo, max: hi})

      partial when is_map_key(partial, "min") or is_map_key(partial, "max") ->
        raise ArgumentError, "incomplete bounds for #{key}"

      _ ->
        base
    end
  end

  defp build_py_option_rule(key, rule, constants) do
    {low, high, nullable} =
      case rule do
        [a, b] ->
          {a, b, false}

        [a, b, nil] ->
          {a, b, true}

        name when is_binary(name) ->
          {Map.fetch!(constants, name), Map.fetch!(constants, name), false}

        _ ->
          raise ArgumentError, "invalid keyword rule for #{key}"
      end

    unless is_integer(low) and is_integer(high) and low <= high and
             low >= -9_223_372_036_854_775_808 and high <= 9_223_372_036_854_775_807,
           do: raise(ArgumentError, "invalid integer range for #{key}")

    %{name: key, type: "i64", required: false, min: low, max: high, nullable: nullable}
  end

  defp build_python_row(
         lib,
         symbol_path,
         route,
         name,
         digest,
         %DiscoveryIR.Item{raw: item} = discovered,
         plan,
         evidence
       ) do
    base = %{
      route: route,
      selection: %{name: name},
      root: length(route) == 2 or is_map(plan),
      provenance: item,
      doc: item["doc"] || ""
    }

    case plan do
      %{parameters: parameters} when length(parameters) > 64 ->
        Map.merge(base, %{reason: "too_many_parameters", projection: nil})

      %{call_kind: call_kind, parameters: parameters, output: output} ->
        if Compiler.name?(name) and byte_size(lib) <= 256 and byte_size(symbol_path) <= 256 do
          true = Regex.match?(~r/\A[0-9a-f]{64}\z/, digest)

          opt_pos = Map.get(plan, :optional_positionals, [])
          mono = if opt_pos == [], do: nil, else: %{optional_positionals: opt_pos}

          ir =
            SemanticIR.linked(
              :python,
              lib,
              symbol_path,
              call_kind,
              parameters,
              output,
              :python_exception,
              %LoweringPlan{
                abi: "owned/3",
                adapter: call_kind,
                definition: Map.take(item, ~w(origin declared_in declared_name)),
                members: plan.members,
                monomorphization: mono,
                signature: item["signatures"]
              },
              kind: call_kind,
              canonical_item: discovered.canonical_item,
              public_route: route,
              overload_policy: plan.overload_policy,
              eligibility: discovered.eligibility,
              loss_reasons: discovered.loss_reasons
            )

          Map.merge(base, %{
            reason: nil,
            projection: SemanticIR.linked_projection(ir, name, digest, evidence, base.doc)
          })
        else
          Map.merge(base, %{reason: "unsupported_identifier", projection: nil})
        end

      reason ->
        Map.merge(base, %{reason: reason, projection: nil})
    end
  end

  # ---------------------------------------------------------------------------
  # Rust item planner (100% general — resources, methods, trait methods,
  # Crubit auto-monomorphization, explicit author monomorphization)
  # ---------------------------------------------------------------------------

  defp plan_rust_item(
         lib,
         prefix,
         symbol,
         route,
         %DiscoveryIR.Item{raw: item} = discovery,
         policy,
         resources,
         monomorphs
       ) do
    cond do
      item["restricted"] ->
        "restricted_declaration"

      item["deprecated"] == true and not allow_deprecated?(policy, route) ->
        "deprecated_declaration"

      borrowed_return?(item) ->
        "borrowed_return_lifetime"

      discovery.eligibility == :unsupported ->
        "unsupported_signature"

      item["conditions"] not in [nil, []] and not Map.has_key?(policy, route) and
          not Map.has_key?(monomorphs, route) ->
        "conditional_requires_explicit_conversion"

      not Regex.match?(
        ~r/\A[a-z][a-z0-9_]*(?:::[A-Za-z][A-Za-z0-9_]*)*::[a-z][a-z0-9_]*\z/,
        route
      ) ->
        "unsupported_identifier"

      true ->
        do_plan_rust_item(lib, prefix, symbol, route, item, policy, resources, monomorphs)
    end
  end

  defp allow_deprecated?(%{allow_deprecated: true}, _route), do: true

  defp allow_deprecated?(%{allow_deprecated: routes}, route) when is_list(routes),
    do: route in routes

  defp allow_deprecated?(_, _), do: false

  defp borrowed_return?(%{"loss_reasons" => reasons}) when is_list(reasons),
    do: Enum.any?(reasons, &(&1["reason"] == "borrowed_return_lifetime"))

  defp borrowed_return?(_), do: false

  defp do_plan_rust_item(lib, prefix, symbol, route, item, policy, resources, monomorphs) do
    rule = Map.get(policy, route)
    mono = Map.get(monomorphs, route)
    owner_name = item["owner_name"]
    has_receiver = is_map(item["receiver"])

    # Resolve concrete Rust arg ASTs & result AST (applying structural substitution)
    with {:ok, rust_arg_asts, rust_res_ast, call_path, used_resources} <-
           resolve_rust_signature(
             lib,
             prefix,
             symbol,
             item,
             owner_name,
             has_receiver,
             resources,
             mono
           ) do
      # The reader is a native intermediate. Preserve its discovered type in
      # lowering evidence and select the copied bytes of the bounded read.
      projected_result_ast =
        if match?(%{"read_limit" => _}, mono) do
          {:path, "alloc", ["alloc", "vec", "Vec"], [{:primitive, "u8"}]}
        else
          rust_res_ast
        end

      rust_args = Enum.map(rust_arg_asts, &RustType.format/1)
      rust_res = RustType.format(rust_res_ast)

      case Static.direct_types(rust_arg_asts, projected_result_ast, resources) do
        {:ok, inputs, output, out_info} ->
          plan =
            apply_rust_buffer_policy(
              rule,
              inputs,
              output,
              out_info,
              rust_args,
              rust_res,
              call_path,
              item,
              has_receiver,
              used_resources
            )

          borrows = for {_, mode} <- inputs, mode in [:borrow, :borrow_mut], do: mode

          if :borrow_mut in borrows and length(borrows) > 1 do
            "unsupported_simultaneous_rust_borrows"
          else
            project_rust(plan, mono)
          end

        nil ->
          "unsupported_direct_types"
      end
    else
      {:error, reason} -> reason
    end
  end

  # Adapt only reviewed argument shapes. Native calls and trait bounds are
  # checked against the consumer crate, including the concrete receiver.
  defp project_rust(plan, %{"read_limit" => limit})
       when is_map(plan) and
              limit in 1..1_048_576 and plan.output == "bytes" do
    %{plan | out_info: Map.put(plan.out_info, :read_limit, limit)}
  end

  defp project_rust(
         %{parameters: [recv], call_kind: :method} = plan,
         %{"configure" => %{"method" => method, "record" => record, "fields" => fields}}
       ) do
    true = recv.mode == "consume" and Compiler.name?(method) and rust_path?(record)
    true = is_map(fields) and map_size(fields) in 1..64

    members =
      for {k, [t, n]} <- Enum.sort(fields) do
        true = Compiler.name?(k) and t in ["u32", "u64"] and is_integer(n) and n > 0
        %{"name" => k, "type" => %{"positive" => t, "max" => n}, "required" => true}
      end

    true = length(members) == map_size(fields)
    config = %{name: "config", type: %{"record" => members}, required: true}
    codecs = (plan.out_info[:arg_codecs] || []) ++ [:record]

    %{
      plan
      | parameters: [recv, config],
        rust_args: plan.rust_args ++ [record],
        out_info: plan.out_info |> Map.put(:configure, method) |> Map.put(:arg_codecs, codecs)
    }
  end

  defp project_rust(
         %{parameters: [recv], call_kind: :method, output: "unit"} = plan,
         %{"writer" => %{"enum" => path, "variants" => variants}}
       ) do
    true =
      rust_path?(path) and is_list(variants) and length(variants) in 1..256 and
        Enum.all?(variants, &Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*\z/, &1))

    format = %{
      name: "format",
      type: %{"enum" => %{"repr" => "string", "values" => variants}},
      required: true
    }

    codecs = (plan.out_info[:arg_codecs] || []) ++ [:enum]

    %{
      plan
      | parameters: [recv, format],
        rust_args: plan.rust_args ++ [path],
        output: "bytes",
        out_info: plan.out_info |> Map.put(:writer, true) |> Map.put(:arg_codecs, codecs)
    }
  end

  defp project_rust(_, %{"read_limit" => _}), do: "invalid_reader_projection"
  defp project_rust(_, %{"configure" => _}), do: "invalid_record_projection"
  defp project_rust(_, %{"writer" => _}), do: "invalid_writer_projection"
  defp project_rust(plan, _), do: plan

  defp rust_path?(path),
    do:
      is_binary(path) and
        Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*(?:::[A-Za-z_][A-Za-z0-9_]*)*\z/, path)

  defp resolve_rust_signature(
         lib,
         _prefix,
         symbol,
         item,
         owner_name,
         has_receiver,
         resources,
         mono
       ) do
    owner_canon = item["owner_canon"]
    owner_res = RustType.lookup_owner_resource(owner_name, owner_canon, resources)
    raw_arg_asts = extract_arg_asts(item)
    expected = length(raw_arg_asts) - if(has_receiver, do: 1, else: 0)

    cond do
      match?(%{"arg_types" => _}, mono) and
          (not is_list(mono["arg_types"]) or length(mono["arg_types"]) != expected) ->
        {:error, "invalid_override_arity"}

      item["generic"] == true and is_nil(mono) ->
        {:error, "generic_requires_monomorphization"}

      item["parameterized_owner"] == true and is_nil(owner_res) and is_nil(mono) ->
        {:error, "parameterized_owner_requires_resource"}

      owner_name != nil and has_receiver and is_nil(owner_res) ->
        {:error, "receiver_requires_resource"}

      true ->
        owner_type_args = RustType.owner_type_args(owner_res)
        method_type_arg_strs = (mono && Map.get(mono, "type_args", [])) || []

        method_type_args =
          Enum.map(method_type_arg_strs, fn s ->
            case RustType.parse(s) do
              {:ok, ast} -> ast
              :error -> {:unsupported, "invalid_type_arg"}
            end
          end)

        owner_ast = build_owner_ast(owner_name, owner_canon, owner_res)

        named_generics =
          Enum.zip(item["owner_generics"] || [], owner_type_args)
          |> Enum.map(fn {g, ast} -> {g, {:owner, ast}} end)
          |> Kernel.++(
            Enum.zip(item["generics"] || [], method_type_args)
            |> Enum.map(fn {g, ast} -> {g, {:method, ast}} end)
          )
          |> Map.new()

        subst_env = %{
          owner_ast: owner_ast,
          owner_type_args: owner_type_args,
          method_type_args: method_type_args,
          named_generics: named_generics,
          borrow_method_arg: mono != nil and Map.get(mono, "borrow_arg") == true
        }

        raw_res_ast = extract_result_ast(item)

        resolved_args = Enum.map(raw_arg_asts, &RustType.substitute(&1, subst_env))

        resolved_args =
          case {mono, resolved_args} do
            {%{"writer" => %{"enum" => path}}, [receiver, _, format_ast]} when is_binary(path) ->
              case RustType.parse(path) do
                {:ok, enum_ast} ->
                  if RustType.path_matches?(format_ast, enum_ast) or
                       same_resource?(format_ast, enum_ast, resources),
                     do: [receiver],
                     else: resolved_args

                :error ->
                  resolved_args
              end

            {%{"arg_types" => types}, _} when is_list(types) ->
              parsed =
                Enum.map(types, fn t ->
                  case RustType.parse(t) do
                    {:ok, ast} -> ast
                    :error -> {:unsupported, "invalid_override_arg"}
                  end
                end)

              args = if has_receiver, do: tl(resolved_args), else: resolved_args

              overrides =
                if mono["borrow_arg"] == true do
                  Enum.zip_with(args, parsed, fn
                    {:ref, false, _, _}, {:ref, _, _, _} = explicit -> explicit
                    {:ref, false, lifetime, _}, owned -> {:ref, false, lifetime, owned}
                    _, explicit -> explicit
                  end)
                else
                  parsed
                end

              if has_receiver, do: [hd(resolved_args) | overrides], else: overrides

            _ ->
              resolved_args
          end

        resolved_res =
          if mono && is_binary(mono["result_type"]) do
            case RustType.parse(mono["result_type"]) do
              {:ok, ast} -> ast
              :error -> {:unsupported, "invalid_override_result"}
            end
          else
            RustType.substitute(raw_res_ast, %{subst_env | borrow_method_arg: false})
          end

        call_path = build_rust_call_path(lib, symbol, owner_name, owner_res, method_type_arg_strs)

        used_resources =
          collect_used_resources(resources, owner_res, resolved_args, resolved_res)

        {:ok, resolved_args, resolved_res, call_path, used_resources}
    end
  end

  defp same_resource?(a, b, resources) do
    case RustType.lookup_resource(a, resources) do
      {:ok, _, _} = resolved -> RustType.lookup_resource(b, resources) == resolved
      :error -> false
    end
  end

  defp build_owner_ast(_owner_name, _owner_canon, %{"rust_type" => rust_ty})
       when is_binary(rust_ty) do
    case RustType.parse(rust_ty) do
      {:ok, ast} -> ast
      :error -> nil
    end
  end

  defp build_owner_ast(_owner_name, owner_canon, _owner_res)
       when is_list(owner_canon) and owner_canon != [] do
    {:path, hd(owner_canon), owner_canon, []}
  end

  defp build_owner_ast(owner_name, _owner_canon, _owner_res) when is_binary(owner_name) do
    case RustType.parse(owner_name) do
      {:ok, ast} -> ast
      :error -> nil
    end
  end

  defp build_owner_ast(_, _, _), do: nil

  defp extract_arg_asts(%{"arg_types_ast" => asts}) when is_list(asts) do
    Enum.map(asts, &RustType.from_observer/1)
  end

  defp extract_arg_asts(item) do
    recv_mode = get_in(item, ["receiver", "kind"])

    Enum.map(item["args"] || [], fn
      "self" ->
        {:self, recv_mode}

      %{"binder" => binder, "index" => idx} ->
        {:generic, "T#{idx}", binder, idx}

      str when is_binary(str) ->
        case RustType.parse(str) do
          {:ok, ast} -> ast
          :error -> {:unsupported, "unparseable_arg"}
        end

      _ ->
        {:unsupported, "unknown_arg"}
    end)
  end

  defp extract_result_ast(%{"result_ast" => ast}) when is_map(ast) do
    RustType.from_observer(ast)
  end

  defp extract_result_ast(%{"result" => res}) when is_binary(res) do
    case RustType.parse(res) do
      {:ok, ast} -> ast
      :error -> {:unsupported, "unparseable_result"}
    end
  end

  defp extract_result_ast(_), do: {:unsupported, "missing_result"}

  defp build_rust_call_path(lib, symbol, owner_name, owner_res, method_type_args) do
    base =
      case {owner_name, owner_res} do
        {name, %{"rust_type" => rust_ty}} when is_binary(name) ->
          case RustType.parse(rust_ty) do
            {:ok, {:path, _crate, segs, args}} when args != [] ->
              fn_name = symbol |> String.split("::") |> List.last()
              ty_args = Enum.map_join(args, ", ", &RustType.format/1)
              "#{Enum.join(segs, "::")}::<#{ty_args}>::#{fn_name}"

            _ ->
              lib <> "::" <> symbol
          end

        _ ->
          lib <> "::" <> symbol
      end

    if method_type_args != [] do
      "#{base}::<#{Enum.join(method_type_args, ", ")}>"
    else
      base
    end
  end

  defp collect_used_resources(resources, owner_res, arg_asts, res_ast) do
    initial =
      case owner_res do
        %{"kind" => k, "rust_type" => rt} -> [{k, rt}]
        _ -> []
      end

    from_sig = RustType.referenced_resources([res_ast | arg_asts], resources)
    Enum.uniq_by(initial ++ from_sig, &elem(&1, 0))
  end

  defp apply_rust_buffer_policy(
         :retain,
         inputs,
         "bytes",
         out_info,
         rust_args,
         rust_res,
         call_path,
         item,
         has_receiver,
         used_resources
       ) do
    build_rust_plan(
      inputs,
      %{"handle" => "buffer"},
      %{out_info | resource: {"buffer", "Vec<u8>"}, result_codec: {:retain, "buffer"}},
      rust_args,
      rust_res,
      call_path,
      item,
      has_receiver,
      Enum.uniq_by([{"buffer", "Vec<u8>"} | used_resources], &elem(&1, 0))
    )
  end

  defp apply_rust_buffer_policy(
         :borrow,
         [{"bytes", nil}],
         output,
         out_info,
         rust_args,
         rust_res,
         call_path,
         item,
         has_receiver,
         used_resources
       ) do
    as_slice? = List.first(rust_args) == "&[u8]"

    build_rust_plan(
      [{%{"handle" => "buffer"}, :borrow}],
      output,
      %{out_info | arg_codecs: [{:handle, "buffer", :borrow, as_slice?}]},
      rust_args,
      rust_res,
      call_path,
      item,
      has_receiver,
      Enum.uniq_by([{"buffer", "Vec<u8>"} | used_resources], &elem(&1, 0))
    )
  end

  defp apply_rust_buffer_policy(r, _, _, _, _, _, _, _, _, _) when r in [:retain, :borrow],
    do: "unsupported_resource_policy"

  defp apply_rust_buffer_policy(
         _rule,
         inputs,
         output,
         out_info,
         rust_args,
         rust_res,
         call_path,
         item,
         has_receiver,
         used_resources
       ) do
    resources =
      case out_info[:resource] do
        {k, rt} -> Enum.uniq_by([{k, rt} | used_resources], &elem(&1, 0))
        _ -> used_resources
      end

    build_rust_plan(
      inputs,
      output,
      out_info,
      rust_args,
      rust_res,
      call_path,
      item,
      has_receiver,
      resources
    )
  end

  defp build_rust_plan(
         inputs,
         output,
         out_info,
         rust_args,
         rust_res,
         call_path,
         item,
         has_receiver,
         resources
       ) do
    parameters =
      inputs
      |> Enum.with_index()
      |> Enum.map(fn {{wire_type, mode}, idx} ->
        slot_name = if has_receiver and idx == 0, do: "self", else: "arg#{idx}"
        base = %{name: slot_name, type: wire_type, required: true}
        if mode, do: Map.put(base, :mode, Atom.to_string(mode)), else: base
      end)

    call_kind =
      cond do
        has_receiver -> :method
        Static.returns_handle?(output) -> :construct
        true -> :call
      end

    %{
      call_kind: call_kind,
      parameters: parameters,
      output: output,
      rust_args: rust_args,
      rust_res: rust_res,
      out_info: out_info,
      rust_path: call_path,
      method_name: item["name"],
      impl_trait: item["impl_trait"],
      resources: resources
    }
  end

  defp build_rust_row(
         lib,
         symbol,
         route,
         name,
         digest,
         %DiscoveryIR.Item{raw: item} = discovered,
         plan
       ) do
    base = %{
      route: route,
      selection: %{name: name},
      root: true,
      provenance: item,
      doc: item["doc"] || ""
    }

    case plan do
      %{call_kind: call_kind, parameters: parameters, output: output} ->
        if Compiler.name?(name) and byte_size(lib) <= 256 and byte_size(symbol) <= 256 do
          true = Regex.match?(~r/\A[0-9a-f]{64}\z/, digest)
          errors = if plan.out_info[:fallible], do: :foreign_error, else: :infallible

          ir =
            SemanticIR.linked(
              :rust,
              lib,
              symbol,
              call_kind,
              parameters,
              output,
              errors,
              %LoweringPlan{
                abi: "owned/3",
                adapter: call_kind,
                definition: Map.take(item, ~w(origin declared_in declared_name)),
                args: plan.rust_args,
                result: plan.rust_res,
                monomorphization: %{
                  rust_path: plan.rust_path,
                  method_name: plan.method_name,
                  impl_trait: plan.impl_trait,
                  out_info: plan.out_info,
                  resources: plan.resources
                },
                signature: item["signature"],
                rust_identity: if(is_map(item["rust_identity"]), do: discovered.canonical_item)
              },
              kind: call_kind,
              canonical_item: discovered.canonical_item,
              public_route: route,
              eligibility: discovered.eligibility,
              loss_reasons: discovered.loss_reasons
            )

          Map.merge(base, %{
            reason: nil,
            projection: SemanticIR.linked_projection(ir, name, digest, %{}, base.doc)
          })
        else
          Map.merge(base, %{reason: "unsupported_identifier", projection: nil})
        end

      reason ->
        Map.merge(base, %{reason: reason, projection: nil})
    end
  end
end
