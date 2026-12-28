defmodule SnakeBridge.Compiler.LinkedFrontend do
  @moduledoc """
  Lower observed declarations to the linked, named-slot ABI.
  Policies resolve missing types or specialize a family of native signatures.
  They cannot introduce candidates.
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
      |> Enum.flat_map(fn inventory ->
        candidates(language, inventory, policy)
        |> Enum.flat_map(fn row ->
          rules = if language == :rust, do: policy, else: Map.get(policy, :conversions, %{})
          Compiler.Pixels.project(row, inventory, rules[row.route])
        end)
      end)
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

    overrides =
      Map.keys(Map.get(policy, :keywords, %{})) ++
        Map.keys(Map.get(policy, :types, %{})) ++ Map.keys(Map.get(policy, :rename, %{}))

    conversions = if language == :rust, do: policy, else: Map.get(policy, :conversions, %{})
    scopes = Map.keys(Map.get(policy, :alternatives, %{}))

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

  @impl true
  def emit(module, rows, id), do: Static.emit_plan(module, rows, id)

  @python %{
    "text" => "string",
    "integer" => "i64",
    "boolean" => "boolean",
    "str" => "string",
    "bytes" => "bytes",
    "int" => "i64",
    "bool" => "boolean",
    "float" => "float"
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

    for item <- symbols do
      route = item["identity"]
      name = Map.get(Map.get(policy, :rename, %{}), route, Macro.underscore(List.last(route)))
      rules = get_in(policy, [:keywords, route]) || %{}

      static_key =
        case route do
          [^lib | rest] -> Enum.join(rest, ".")
          _ -> List.last(route)
        end

      griffe_item = Map.get(static_items, static_key)
      mypy_res = Map.get(mypy_results, "#{lib}.#{static_key}")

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

      shape =
        case item do
          %{
            "identity" => [^lib, symbol],
            "kind" => "call",
            "activity" => "sync",
            "signatures" => [sig]
          } ->
            cond do
              not Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\z/, lib) or
                  not Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]*\z/, symbol) ->
                "unsupported_identifier"

              MapSet.member?(stubtest_drifts, "#{lib}.#{symbol}") ->
                "stub_runtime_drift"

              true ->
                hint = get_in(policy, [:types, route])
                conversion = get_in(policy, [:conversions, route])

                case reconcile_static(
                       griffe_item,
                       mypy_res,
                       sig,
                       get_in(policy, [:alternatives, lib]) || [],
                       hint,
                       conversion,
                       rules
                     ) do
                  {:error, reason} ->
                    reason

                  resolved ->
                    python_shape(sig, hint, resolved, conversion, rules)
                end
            end

          _ ->
            "requires_sync_module_function"
        end

      origin = List.first(item["origin"] || [lib])

      sources =
        for %{"identity" => [id]} = m <- env["modules"],
            id != lib,
            id == origin or m["origin"] == "native",
            into: %{},
            do: {id, m["content_sha256"]}

      if is_tuple(shape) and
           (digest == "unknown" or "unknown" in Map.values(sources) or
              (origin != lib and not Map.has_key?(sources, origin))),
         do: raise(ArgumentError, "unverified source for #{lib}.#{List.last(route)}")

      opts =
        if is_tuple(shape),
          do: reviewed_options(item, griffe_item, shape, rules, constants),
          else: []

      row(
        :python,
        lib,
        List.last(route),
        route,
        name,
        digest,
        item,
        shape,
        %{"sources" => sources},
        opts
      )
    end
  end

  defp candidates(
         :rust,
         %{"namespace" => ns, "source_sha256" => digest, "items" => items},
         policy
       ) do
    [lib | prefix] = String.split(ns, "::")

    Enum.flat_map(items, fn item ->
      owner = item["owner_name"]
      parts = if owner, do: [owner, item["name"]], else: [item["name"]]
      symbol = Enum.join(prefix ++ parts, "::")
      route = lib <> "::" <> symbol
      name = Enum.map_join(parts, "_", &Macro.underscore/1)

      shape =
        cond do
          item["restricted"] ->
            "restricted_declaration"

          item["conditions"] not in [nil, []] and not Map.has_key?(policy, route) ->
            "conditional_requires_explicit_conversion"

          not Regex.match?(
            ~r/\A[a-z][a-z0-9_]*(?:::[A-Za-z][A-Za-z0-9_]*)*::[a-z][a-z0-9_]*\z/,
            route
          ) ->
            "unsupported_identifier"

          true ->
            rule = Map.get(policy, route, :owned)
            shape = rust_shape(item, rule)

            case {rule, shape} do
              {:retain, {inputs, "bytes", :direct}} -> {inputs, "handle", :direct}
              {:borrow, {["bytes"], out, :direct}} -> {["handle"], out, :direct}
              {r, _} when r in [:retain, :borrow] -> "unsupported_resource_policy"
              _ -> shape
            end
        end

      item =
        case policy[route] do
          {:reader, type} when is_binary(type) ->
            unless Regex.match?(~r/\A[a-z][a-z0-9_]*(?:::[A-Za-z][A-Za-z0-9_]*)+\z/, type),
              do: raise(ArgumentError, "invalid default type for #{route}")

            Map.put(item, "reader_default", type)

          _ ->
            item
        end

      base = row(:rust, lib, symbol, route, name, digest, item, shape, %{}, [])

      case shape do
        {input, "string", :deserialize_json} ->
          [
            base,
            row(
              :rust,
              lib,
              symbol,
              route <> "#value",
              name <> "_value",
              digest,
              item,
              {input, "json", :parse_json},
              %{},
              []
            )
          ]

        _ ->
          [base]
      end
    end)
  end

  # Reconcile griffe static facts + mypy call-site oracle results (replaces handwritten stub matcher).
  defp reconcile_static(nil, nil, _, _, _, _, _), do: nil

  defp reconcile_static(
         griffe,
         mypy,
         %{"parameters" => live},
         preferences,
         hint,
         conversion,
         rules
       ) do
    fixed = required(live)
    n = length(fixed)

    cond do
      is_map(mypy) and mypy["ok"] == false ->
        {:error, "conflicting_type_policy"}

      is_map(mypy) and
          Enum.any?(mypy["warnings"] || [], &(&1["reason"] == "catchall_overload_fallback")) ->
        {:error, "catchall_overload_fallback"}

      is_map(mypy) and mypy["overload_policy"] == "union_fallback" and is_nil(conversion) ->
        {:error, "ambiguous_stub_overload"}

      is_map(mypy) ->
        inputs = if hint, do: List.wrap(elem(hint, 0)), else: List.duplicate(nil, n)

        out =
          case mypy["revealed_normalized"] do
            [single] -> resolve_static_domain(single, preferences)
            _ -> nil
          end

        {inputs, out}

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
            hints = if hint, do: List.wrap(elem(hint, 0)), else: List.duplicate(nil, n)

            inputs =
              Enum.with_index(fixed, fn live_p, i ->
                gp = Map.get(g_by_name, live_p["name"]) || Enum.at(g_params, i)
                raw = gp && gp["type_raw"]
                resolve_static_input(raw, Enum.at(hints, i), preferences)
              end)

            out = resolve_static_domain(griffe["returns_raw"], preferences)
            {inputs, out}
          end
        end

      true ->
        nil
    end
  end

  defp resolve_static_input(nil, _hint, _prefs), do: nil
  defp resolve_static_input("unknown", _hint, _prefs), do: nil

  defp resolve_static_input(raw, hint, preferences) when is_binary(raw) do
    arms = split_union_arms(raw)

    cond do
      hint && Enum.any?(arms, &arm_accepts?(&1, hint)) ->
        hint

      length(arms) > 1 ->
        case Enum.uniq(
               for {arm, type} <- preferences,
                   arm in arms,
                   Map.get(@python, arm) == type or (arm == "Any" and type == "json"),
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

      trimmed in ~w(string bytes boolean float i64 json) ->
        trimmed

      Map.has_key?(@python, trimmed) ->
        Map.fetch!(@python, trimmed)

      Regex.match?(~r/\Alist\[.+\]\z/, trimmed) or trimmed == "list" ->
        "list"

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
      {"str", "string"} ->
        true

      {"bytes", "bytes"} ->
        true

      {"ReadableBuffer", "bytes"} ->
        true

      {"int", t} when t in ["i64", "boolean"] ->
        true

      {"SupportsIndex", "i64"} ->
        true

      {"bool", "boolean"} ->
        true

      {"float", t} when t in ["float", "i64", "boolean"] ->
        true

      {"SupportsFloat", t} when t in ["float", "i64", "boolean"] ->
        true

      {"_SupportsFloatOrIndex", t} when t in ["float", "i64", "boolean"] ->
        true

      {"Sized", "handle"} ->
        true

      {"Any", _} ->
        true

      {"None", "null"} ->
        true

      {a, "list"} ->
        String.starts_with?(a, "Iterable[") or String.starts_with?(a, "Sequence[") or
          String.starts_with?(a, "list[") or a == "list"

      {a, _} ->
        type_var?(a)
    end
  end

  defp static_option_supported?(%{"type_raw" => raw}, rule) when is_binary(raw) do
    if raw == "unknown" do
      true
    else
      arms = split_union_arms(raw)
      int_ok = "int" in arms or "float" in arms
      null_ok = not match?([_, _, nil], rule) or "None" in arms
      int_ok and null_ok
    end
  end

  defp static_option_supported?(_, _), do: true

  defp required(params) do
    for p <- params,
        p["kind"] not in ["var_positional", "var_keyword"],
        p["default"]["status"] == "missing",
        do: p
  end

  @copied ~w(string bytes boolean float i64 json)
  defp python_shape(%{"parameters" => params, "returns" => out}, hint, stub, conversion, rules) do
    fixed = required(params)
    n = length(fixed)
    unknown = List.duplicate(nil, n)
    {a, b} = hint || {unknown, nil}
    {x, y} = stub || {unknown, nil}
    hints = List.wrap(a)

    inputs =
      for {p, t, h} <- Enum.zip([fixed, x, hints]) do
        live = python_type(p["type"])
        resolve(live, t, h)
      end

    output = resolve(python_type(out), y, b)

    cond do
      n > 64 or length(hints) != n or length(x) != n ->
        "conflicting_type_policy"

      n == 0 and params != [] and map_size(rules) == 0 ->
        "requires_explicit_projection"

      :conflict in [output | inputs] ->
        "conflicting_type_policy"

      conversion == "binary_reader" and n == 1 and hd(fixed) == hd(params) and
        hd(params)["kind"] in ["positional_only", "positional_or_keyword"] and
        inputs in [[:unsupported], [nil]] and output in [:unsupported, nil] ->
        {"reader", "bytes", :reader}

      is_map(conversion) and n == 1 and hd(fixed) == hd(params) and
        hd(params)["kind"] in ["positional_only", "positional_or_keyword"] and
        inputs in [[:unsupported], [nil]] and output in [:unsupported, nil] and
          Enum.any?(
            params,
            &(&1["name"] == conversion["formats"] and
                &1["kind"] in ["keyword_only", "positional_or_keyword"] and
                  &1["default"]["status"] in ["literal", "present_unknown"])
          ) ->
        {"bmp", "list", :dimensions}

      conversion == "deserialize_json" and {inputs, output} == {["bytes"], "json"} ->
        {"json_bytes", "json", :deserialize_json}

      conversion == "copy_bytes" and {inputs, output} == {["bytes"], "bytes"} ->
        {inputs, output, :direct}

      conversion == :retain and {inputs, output} == {["bytes"], "handle"} ->
        {inputs, output, :direct}

      conversion == :borrow and inputs == ["handle"] and output in @copied ->
        {inputs, output, :direct}

      conversion == :list and {inputs, output} == {["list"], "list"} ->
        {inputs, output, :direct}

      not is_nil(conversion) ->
        "unsupported_conversion_signature"

      Enum.any?(Enum.zip([inputs, fixed, x]), fn {type, p, t} ->
        type == "bytes" and (output == "bytes" or (p["type"] == "unknown" and t == nil))
      end) ->
        "requires_reviewed_byte_conversion"

      Enum.any?([output | inputs], &(&1 not in @copied)) ->
        "unsupported_or_missing_type"

      true ->
        {inputs, output, :direct}
    end
  end

  defp resolve(live, stub, hint) do
    case [live, stub, hint] |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      [type] -> type
      [] -> nil
      _ -> :conflict
    end
  end

  defp python_type(%{"kind" => "python", "identity" => [type]}),
    do: Map.get(@python, type, :unsupported)

  defp python_type("unknown"), do: nil
  defp python_type(type), do: Map.get(@python, type, :unsupported)

  defp rust_shape(
         %{
           "owner" => nil,
           "generic_conversion" => %{
             "bound" => "Deserialize",
             "borrow" => input,
             "result" => "parameter"
           }
         },
         :json
       )
       when input in ["string", "bytes"], do: {input, "string", :deserialize_json}

  defp rust_shape(
         %{
           "owner" => nil,
           "generic_conversion" => %{
             "bound" => "Serialize",
             "borrow" => "parameter",
             "result" => out
           }
         },
         :json
       )
       when out in ["String", "Vec<u8>"],
       do: {"json", if(out == "String", do: "string", else: "bytes"), :serialize_json}

  defp rust_shape(
         %{
           "owner" => nil,
           "args" => ["&[u8]"],
           "generic" => false
         },
         %{"mime" => _}
       ),
       do: {"bytes", "string", :mime_type}

  defp rust_shape(
         %{
           "parameterized_owner" => true,
           "args" => [%{"binder" => "owner", "index" => 0} | tail],
           "generic" => false
         },
         {:reader, default}
       )
       when (tail == [] and is_nil(default)) or (length(tail) == 1 and is_binary(default)),
       do: {"bytes", "bytes", :reader}

  defp rust_shape(
         %{
           "owner_name" => owner,
           "parameterized_owner" => true,
           "args" => ["self"],
           "generic" => false
         },
         %{"reader" => owner}
       ),
       do: {"bmp", "list", :dimensions}

  defp rust_shape(%{"owner" => nil, "args" => args, "result" => out, "generic" => false}, rule)
       when rule in [:owned, :retain, :borrow] do
    case Static.direct_types(args, out) do
      nil -> "unsupported_direct_types"
      {input, output} -> {input, output, :direct}
    end
  end

  defp rust_shape(_, _), do: "unsupported_native_signature"

  defp row(lang, lib, symbol, route, name, digest, item, shape, evidence, opts) do
    shape =
      if is_binary(shape) or
           (Compiler.name?(name) and byte_size(lib) <= 256 and byte_size(symbol) <= 256),
         do: shape,
         else: "unsupported_identifier"

    base = %{
      route: route,
      selection: %{name: name},
      root: true,
      provenance: item,
      doc: item["doc"] || ""
    }

    case shape do
      {input, output, adapter} ->
        true = Regex.match?(~r/\A[0-9a-f]{64}\z/, digest)

        errors =
          cond do
            lang == :python -> :python_exception
            adapter != :direct or Static.fallible?(item["result"]) -> :foreign_error
            true -> :infallible
          end

        fixed = fixed_parameters(lang, item, input)
        parameters = fixed ++ opts

        keywords =
          if lang == :python do
            native = hd(item["signatures"])["parameters"]
            keys = for %{"kind" => "keyword_only", "name" => key} <- native, do: key
            for p <- parameters, not p.required or p.name in keys, do: p.name
          else
            []
          end

        discovered =
          if lang == :rust,
            do: DiscoveryIR.from_rust_item(route, item),
            else: DiscoveryIR.from_python_item(route, item)

        ir =
          SemanticIR.linked(
            lang,
            lib,
            symbol,
            adapter,
            parameters,
            output,
            errors,
            %LoweringPlan{
              abi: "owned/2",
              adapter: adapter,
              definition: Map.take(item, ~w(origin declared_in declared_name)),
              args: item["args"],
              reader_default: item["reader_default"],
              result: item["result"],
              keywords: keywords,
              signature: item["signature"] || item["signatures"],
              rust_identity:
                if(lang == :rust and is_map(item["rust_identity"]),
                  do: discovered.canonical_item
                )
            },
            canonical_item: discovered.canonical_item,
            public_route: route,
            eligibility: discovered.eligibility,
            loss_reasons: discovered.loss_reasons
          )

        ir = if adapter == :reader, do: put_in(ir.semantic[:output_limit], 262_144), else: ir

        Map.merge(base, %{
          reason: nil,
          projection: SemanticIR.linked_projection(ir, name, digest, evidence, base.doc)
        })

      reason ->
        Map.merge(base, %{reason: reason, projection: nil})
    end
  end

  defp fixed_parameters(:python, item, input) do
    params = required(hd(item["signatures"])["parameters"])
    true = length(params) == length(List.wrap(input))
    Enum.zip_with(params, List.wrap(input), fn p, t -> SemanticIR.required(p["name"], t) end)
  end

  defp fixed_parameters(:rust, _, input) do
    Enum.with_index(List.wrap(input), fn t, i -> SemanticIR.required("arg#{i}", t) end)
  end

  defp reviewed_options(_, _, _, rules, _) when rules == %{}, do: []

  defp reviewed_options(
         %{"signatures" => [%{"parameters" => params}]},
         griffe_item,
         {_, _, adapter},
         rules,
         constants
       )
       when is_map(rules) and map_size(rules) < 64 and adapter == :direct do
    g_by_name = Map.new((griffe_item && griffe_item["parameters"]) || [], &{&1["name"], &1})

    options =
      for %{"name" => key, "kind" => kind, "default" => %{"status" => status}} <- params,
          kind in ["positional_or_keyword", "keyword_only"],
          status in ["present_unknown", "literal"],
          Map.has_key?(rules, key),
          static_option_supported?(Map.get(g_by_name, key), rules[key]) do
        {low, high, nullable} =
          case rules[key] do
            [a, b] ->
              {a, b, false}

            [a, b, nil] ->
              {a, b, true}

            name when is_binary(name) ->
              n = Map.fetch!(constants, name)
              {n, n, false}

            _ ->
              raise ArgumentError, "invalid keyword rule for #{key}"
          end

        unless is_integer(low) and
                 is_integer(high) and low <= high and
                 low >= -9_223_372_036_854_775_808 and high <= 9_223_372_036_854_775_807,
               do: raise(ArgumentError, "invalid integer range for #{key}")

        %{name: key, type: "i64", required: false, min: low, max: high, nullable: nullable}
      end

    if length(options) != map_size(rules), do: raise(ArgumentError, "unverified optional keyword")
    options
  end

  defp reviewed_options(_, _, _, _, _), do: raise(ArgumentError, "unsupported keyword policy")
end
