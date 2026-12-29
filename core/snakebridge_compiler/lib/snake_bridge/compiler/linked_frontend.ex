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
  alias SnakeBridge.Compiler.{DiscoveryIR, LoweringPlan, SemanticIR, Static}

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
          else: Enum.map(modules, &Map.take(&1, ~w(root environment interpreter_sha256)))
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
    rows =
      modules
      |> Enum.flat_map(&candidates(language, &1, policy))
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
        Map.get(policy, :consume, []) ++ Map.get(policy, :documents, [])

    conversions = Map.get(policy, :conversions, %{})
    scopes = Map.keys(Map.get(policy, :alternatives, %{}))
    {overrides, conversions, scopes}
  end

  defp policy_validation_sets(:rust, policy) do
    reserved = [:documents, :resources, :monomorphize, :rename]
    route_rules = Map.drop(policy, reserved)
    monos = Map.get(policy, :monomorphize, %{})
    renames = Map.keys(Map.get(policy, :rename, %{}))
    {Map.keys(monos) ++ renames ++ Map.get(policy, :documents, []), route_rules, []}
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
      for [^lib, owner, name] = path <- Map.keys(Map.get(policy, :types, %{})),
          not is_nil(lookup_py_resource(resources, lib, owner)),
          not MapSet.member?(known, path),
          get_in(static_items, [owner <> "." <> name, "kind"]) == "attr" do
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

      griffe_item = Map.get(static_items, symbol_path)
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

      # A single revealed result cannot rule out overlapping definitions.
      length(item["overloads"] || []) > 1 ->
        "ambiguous_stub_overload"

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
            keywords: [],
            members: %{"read_limit" => limit},
            overload_policy: :monomorphic
          }
        else
          _ -> "invalid_reader_projection"
        end

      kind == "attr" and length(rel_parts) == 2 ->
        plan_python_attr(lib, rel_parts, route, policy, resources)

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
          constants
        )

      true ->
        "requires_supported_python_callable"
    end
  end

  defp valid_python_route?(lib, rel_parts) do
    Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\z/, lib) and
      rel_parts != [] and
      Enum.all?(rel_parts, &Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]*\z/, &1))
  end

  defp lookup_py_resource(resources, lib, cls_name) do
    Map.get(resources, "#{lib}.#{cls_name}") || Map.get(resources, cls_name)
  end

  defp plan_python_attr(lib, [cls_name, _attr], route, policy, resources) do
    res = lookup_py_resource(resources, lib, cls_name)
    hint = get_in(policy, [:types, route])

    case {res, hint} do
      {%{"kind" => rkind}, {[], out}} ->
        %{
          call_kind: :attr,
          parameters: [
            %{name: "self", type: %{"handle" => rkind}, required: true, mode: "borrow"}
          ],
          output: out,
          keywords: [],
          members: %{"receiver_type" => cls_name},
          overload_policy: :monomorphic
        }

      _ ->
        "requires_resource_and_type_declaration"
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
             constants
           ) do
        {:ok, fixed_params, opt_params, keywords, overload_policy} ->
          members =
            %{"receiver_type" => cls_name}
            |> maybe_put("finalizer", res["finalizer"])

          %{
            call_kind: :construct,
            parameters: fixed_params ++ opt_params,
            output: %{"handle" => rkind},
            keywords: keywords,
            members: members,
            overload_policy: overload_policy
          }

        {:error, reason} ->
          reason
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
      {"method", %{"kind" => rkind}} ->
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
               constants
             ) do
          {:ok, fixed_params, opt_params, keywords, overload_policy} ->
            out = resolve_python_output(sig, griffe_item, mypy_res, hint_out, policy, lib)

            if valid_wire_type?(out) do
              mode = if MapSet.member?(consume_set, route), do: "consume", else: "borrow"
              recv = %{name: "self", type: %{"handle" => rkind}, required: true, mode: mode}

              members =
                %{"receiver_type" => cls_name}
                |> maybe_put("finalizer", output_finalizer(out, resources))

              %{
                call_kind: :method,
                parameters: [recv | fixed_params] ++ opt_params,
                output: out,
                keywords: keywords,
                members: members,
                overload_policy: overload_policy
              }
            else
              "unsupported_or_missing_type"
            end

          {:error, reason} ->
            reason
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
         constants
       ) do
    hint = get_in(policy, [:types, route])
    conversion = get_in(policy, [:conversions, route])
    preferences = get_in(policy, [:alternatives, lib]) || []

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

          n == 0 and sig["parameters"] != [] and map_size(rules) == 0 ->
            "requires_explicit_projection"

          true ->
            g_params = (griffe_item && griffe_item["parameters"]) || []
            g_by_name = Map.new(g_params, &{&1["name"], &1})

            inputs =
              Enum.with_index(fixed, fn live_p, i ->
                live = python_type(live_p["type"])
                gp = Map.get(g_by_name, live_p["name"]) || Enum.at(g_params, i)
                h = Enum.at(hint_in, i)
                st = resolve_static_input(gp && gp["type_raw"], h, preferences)
                reconcile_three(live, st, h)
              end)

            mypy_out =
              case mypy_res && mypy_res["revealed_normalized"] do
                [single] -> resolve_static_domain(single, preferences)
                _ -> nil
              end

            griffe_out =
              resolve_static_domain(griffe_item && griffe_item["returns_raw"], preferences)

            out = reconcile_three(python_type(sig["returns"]), mypy_out || griffe_out, hint_out)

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
                    if match?(%{"handle" => _}, t), do: Map.put(base, :mode, "borrow"), else: base
                  end)

                opt_params = reviewed_py_options(item, griffe_item, rules, constants)
                parameters = fixed_params ++ opt_params

                native_kw =
                  for %{"kind" => "keyword_only", "name" => key} <- sig["parameters"], do: key

                keywords = for p <- parameters, not p.required or p.name in native_kw, do: p.name

                members =
                  case output_finalizer(out, resources) do
                    nil -> nil
                    fin -> %{"finalizer" => fin}
                  end

                %{
                  call_kind: :call,
                  parameters: parameters,
                  output: out,
                  keywords: keywords,
                  members: members,
                  overload_policy: overload_policy
                }
            end
        end
    end
  end

  defp plan_python_call(_, _, _, _, _, _, _, _, _), do: "requires_sync_module_function"

  defp apply_py_resource_conversion(:retain, ["bytes"], "bytes"),
    do: {["bytes"], %{"handle" => "buffer"}}

  defp apply_py_resource_conversion(_, inputs, out), do: {inputs, out}

  defp resolve_python_inputs(sig, griffe_item, mypy_res, hint_in, policy, lib, rules, constants) do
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
          live = python_type(live_p["type"])
          gp = Map.get(g_by_name, live_p["name"]) || Enum.at(g_params, i)
          h = Enum.at(hints, i)
          st = resolve_static_input(gp && gp["type_raw"], h, preferences)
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

          opt_params =
            reviewed_py_options(%{"signatures" => [sig]}, griffe_item, rules, constants)

          native_kw = for %{"kind" => "keyword_only", "name" => key} <- sig["parameters"], do: key
          all_params = fixed_params ++ opt_params
          keywords = for p <- all_params, not p.required or p.name in native_kw, do: p.name

          overload_policy =
            case mypy_res && mypy_res["overload_policy"] do
              "unverified" -> :unverified
              "union_fallback" -> :union_fallback
              _ -> :monomorphic
            end

          {:ok, fixed_params, opt_params, keywords, overload_policy}
      end
    end
  end

  defp resolve_python_output(sig, griffe_item, mypy_res, hint_out, policy, lib) do
    preferences = get_in(policy, [:alternatives, lib]) || []

    mypy_out =
      case mypy_res && mypy_res["revealed_normalized"] do
        [single] -> resolve_static_domain(single, preferences)
        _ -> nil
      end

    griffe_out = resolve_static_domain(griffe_item && griffe_item["returns_raw"], preferences)

    reconcile_three(python_type(sig["returns"]), mypy_out || griffe_out, hint_out)
  end

  defp output_finalizer(%{"handle" => kind}, resources) do
    Enum.find_value(resources, fn
      {_, %{"kind" => ^kind, "finalizer" => fin}} when is_binary(fin) -> fin
      _ -> nil
    end)
  end

  defp output_finalizer(_, _), do: nil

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

  defp valid_wire_type?(nil), do: false
  defp valid_wire_type?(:unsupported), do: false
  defp valid_wire_type?(:conflict), do: false

  defp valid_wire_type?(t) when is_binary(t),
    do: t in ~w(unit boolean i8 i16 i32 i64 u8 u16 u32 u64 f32 f64 string bytes json)

  defp valid_wire_type?(t) when is_map(t), do: map_size(t) == 1
  defp valid_wire_type?(_), do: false

  defp reconcile_three(live, stub, hint) do
    case [live, stub, hint] |> Enum.reject(&(&1 in [nil, :unsupported])) |> Enum.uniq() do
      [type] -> type
      [] -> if :unsupported in [live, stub], do: :unsupported, else: nil
      _ -> :conflict
    end
  end

  defp python_type(%{"kind" => "python", "identity" => [type]}),
    do: Map.get(@python_scalars, type)

  defp python_type("unknown"), do: nil
  defp python_type(type), do: Map.get(@python_scalars, type, :unsupported)

  defp resolve_static_input(nil, _hint, _prefs), do: nil
  defp resolve_static_input("unknown", _hint, _prefs), do: nil

  defp resolve_static_input(raw, hint, preferences) when is_binary(raw) do
    arms = split_union_arms(raw)
    norm_hint = hint

    cond do
      is_binary(norm_hint) and Enum.any?(arms, &arm_accepts?(&1, norm_hint)) ->
        norm_hint

      length(arms) > 1 ->
        case Enum.uniq(
               for {arm, type} <- preferences,
                   arm in arms,
                   Map.get(@python_scalars, arm) == type or
                     (arm == "Any" and type == "json"),
                   do: type
             ) do
          [type] -> type
          _ -> :unsupported
        end

      true ->
        resolve_static_domain(hd(arms), preferences)
    end
  end

  defp resolve_static_domain(nil, _), do: nil
  defp resolve_static_domain("unknown", _), do: nil

  defp resolve_static_domain(raw, preferences) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed in ["Any", "typing.Any", "any"] ->
        if({"Any", "json"} in preferences, do: "json", else: :unsupported)

      trimmed in ~w(string bytes boolean f64 i64 json unit) ->
        trimmed

      Map.has_key?(@python_scalars, trimmed) ->
        Map.fetch!(@python_scalars, trimmed)

      trimmed in ["list[int]", "list[builtins.int]"] ->
        %{"list" => "i64"}

      type_var?(trimmed) ->
        nil

      true ->
        :unsupported
    end
  end

  defp type_var?(name), do: Regex.match?(~r/\A_?[A-Z][0-9]*(_co|_contra)?\z/, name)

  defp split_union_arms(raw) do
    trimmed = String.trim(raw)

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

  defp required_py_params(params) do
    for p <- params,
        p["kind"] not in ["var_positional", "var_keyword"],
        p["default"]["status"] == "missing",
        do: p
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
    norm = type
    nullable = Map.get(spec, "nullable", false)
    base = %{name: key, type: norm, required: false, nullable: nullable}

    case spec do
      %{"min" => lo, "max" => hi} -> Map.merge(base, %{min: lo, max: hi})
      _ -> base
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
      %{call_kind: call_kind, parameters: parameters, output: output, keywords: keywords} ->
        if Compiler.name?(name) and byte_size(lib) <= 256 and byte_size(symbol_path) <= 256 do
          true = Regex.match?(~r/\A[0-9a-f]{64}\z/, digest)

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
                abi: "owned/2",
                adapter: call_kind,
                definition: Map.take(item, ~w(origin declared_in declared_name)),
                keywords: keywords,
                members: plan.members,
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

  defp borrowed_return?(%{"loss_reasons" => reasons}) when is_list(reasons),
    do: Enum.any?(reasons, &(&1["reason"] == "borrowed_return_lifetime"))

  defp borrowed_return?(_), do: false

  defp do_plan_rust_item(lib, prefix, symbol, route, item, policy, resources, monomorphs) do
    rule = Map.get(policy, route)
    mono = Map.get(monomorphs, route)
    owner_name = item["owner_name"]
    has_receiver = is_map(item["receiver"])

    # Resolve concrete Rust arg types & result type (applying monomorphization if declared)
    with {:ok, rust_args, rust_res, call_path, used_resources} <-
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
      projected_result = if match?(%{"read_limit" => _}, mono), do: "Vec<u8>", else: rust_res

      case Static.direct_types(rust_args, projected_result, resources) do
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

    %{
      plan
      | parameters: [recv, config],
        rust_args: plan.rust_args ++ [record],
        out_info: Map.put(plan.out_info, :configure, method)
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

    %{
      plan
      | parameters: [recv, format],
        rust_args: plan.rust_args ++ [path],
        output: "bytes",
        out_info: Map.put(plan.out_info, :writer, true)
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
    raw_args = item["args"] || []
    raw_res = item["result"]
    owner_res = owner_name && Map.get(resources, owner_name)

    cond do
      item["generic"] == true and is_nil(mono) ->
        {:error, "generic_requires_monomorphization"}

      item["parameterized_owner"] == true and is_nil(owner_res) and is_nil(mono) ->
        {:error, "parameterized_owner_requires_resource"}

      owner_name != nil and has_receiver and is_nil(owner_res) ->
        {:error, "receiver_requires_resource"}

      true ->
        owner_type_args = extract_owner_type_args(owner_res)
        method_type_args = (mono && Map.get(mono, "type_args", [])) || []
        all_generics = (item["owner_generics"] || []) ++ (item["generics"] || [])
        all_type_args = owner_type_args ++ method_type_args

        resolved_args =
          Enum.map(raw_args, fn
            "self" ->
              case item["receiver"]["kind"] do
                "borrow" -> "&" <> owner_name
                "borrow_mut" -> "&mut " <> owner_name
                "consume" -> owner_name
              end

            %{"binder" => "owner", "index" => i} ->
              Enum.at(owner_type_args, i, "unknown")

            %{"binder" => "method", "index" => i} ->
              arg = Enum.at(method_type_args, i, "unknown")
              if mono && Map.get(mono, "borrow_arg"), do: "&" <> arg, else: arg

            other when is_binary(other) ->
              substitute_rust_generics(
                other,
                all_generics,
                all_type_args,
                owner_name,
                owner_res
              )

            _ ->
              "unknown"
          end)

        resolved_args =
          case {mono, resolved_args} do
            {%{"writer" => %{"enum" => path}}, [receiver, _, format]} when is_binary(path) ->
              if List.last(String.split(path, "::")) == format,
                do: [receiver],
                else: resolved_args

            {%{"arg_types" => types}, _} when is_list(types) ->
              types

            _ ->
              resolved_args
          end

        resolved_res =
          cond do
            mono && is_binary(mono["result_type"]) ->
              mono["result_type"]

            true ->
              substitute_rust_generics(
                raw_res,
                all_generics,
                all_type_args,
                owner_name,
                owner_res
              )
          end

        call_path = build_rust_call_path(lib, symbol, owner_name, owner_res, method_type_args)

        used_resources =
          collect_used_resources(resources, owner_res, resolved_args, resolved_res)

        {:ok, resolved_args, resolved_res, call_path, used_resources}
    end
  end

  defp extract_owner_type_args(%{"rust_type" => rust_ty}) do
    case Regex.run(~r/<(.+)>\z/, rust_ty) do
      [_, inner] -> String.split(inner, ",") |> Enum.map(&String.trim/1)
      _ -> []
    end
  end

  defp extract_owner_type_args(_), do: []

  defp substitute_rust_generics(type_str, generics, type_args, owner_name, _owner_res)
       when is_binary(type_str) do
    type_str =
      if owner_name && type_str == "Self",
        do: owner_name,
        else: String.replace(type_str, ~r/\bSelf\b/, owner_name || "Self")

    Enum.zip(generics, type_args)
    |> Enum.reduce(type_str, fn {param, concrete}, acc ->
      String.replace(acc, ~r/\b#{Regex.escape(param)}\b/, concrete)
    end)
  end

  defp substitute_rust_generics(other, _, _, _, _), do: other

  defp build_rust_call_path(lib, symbol, owner_name, owner_res, method_type_args) do
    base =
      case {owner_name, owner_res} do
        {name, %{"rust_type" => rust_ty}} when is_binary(name) ->
          if String.contains?(rust_ty, "<") do
            [ty_base, ty_args] = String.split(rust_ty, "<", parts: 2)
            fn_name = symbol |> String.split("::") |> List.last()
            "#{ty_base}::<#{ty_args}::#{fn_name}"
          else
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

  defp collect_used_resources(resources, owner_res, args, res) do
    initial =
      case owner_res do
        %{"kind" => k, "rust_type" => rt} -> [{k, rt}]
        _ -> []
      end

    from_sig =
      for {short, %{"kind" => k, "rust_type" => rt}} <- resources,
          Enum.any?([res | args], &String.contains?(to_string(&1), short)),
          do: {k, rt}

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
      %{out_info | resource: {"buffer", "Vec<u8>"}},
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
    build_rust_plan(
      [{%{"handle" => "buffer"}, :borrow}],
      output,
      out_info,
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
                abi: "owned/2",
                adapter: call_kind,
                definition: Map.take(item, ~w(origin declared_in declared_name)),
                args: plan.rust_args,
                result: plan.rust_res,
                keywords: [],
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
