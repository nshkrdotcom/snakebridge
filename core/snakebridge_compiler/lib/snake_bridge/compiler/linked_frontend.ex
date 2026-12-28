defmodule SnakeBridge.Compiler.LinkedFrontend do
  @moduledoc """
  Lower observed declarations to the linked, named-slot ABI.
  Policies resolve missing types or specialize a family of native signatures.
  They cannot introduce candidates.
  """
  @behaviour SnakeBridge.Compiler.Frontend
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Static, OperationIR}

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

    stubs = Enum.group_by(get_in(observed, ["stub", "symbols"]) || [], & &1["identity"])

    stub_failures = MapSet.new(get_in(observed, ["stub", "failures"]) || [], & &1["identity"])

    constants =
      for %{"kind" => "get", "identity" => [^lib, k], "integer" => n} <- symbols,
          into: %{},
          do: {k, n}

    for item <- symbols do
      route = item["identity"]
      name = Map.get(Map.get(policy, :rename, %{}), route, Macro.underscore(List.last(route)))

      rules = get_in(policy, [:keywords, route]) || %{}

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

              MapSet.member?(stub_failures, route) ->
                "unsupported_stub_declaration"

              true ->
                hint = get_in(policy, [:types, route])

                case reconcile_stubs(
                       stubs[route],
                       sig,
                       get_in(policy, [:alternatives, lib]) || [],
                       hint,
                       rules
                     ) do
                  {:error, reason} ->
                    reason

                  stub ->
                    python_shape(
                      sig,
                      hint,
                      stub,
                      get_in(policy, [:conversions, route]),
                      rules
                    )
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

      opts = if is_tuple(shape), do: reviewed_options(item, shape, rules, constants), else: []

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

  # A stub may narrow an untyped live callable. It never contributes a route.
  defp reconcile_stubs(nil, _, _, _, _), do: nil

  defp reconcile_stubs(rows, %{"parameters" => live}, preferences, hint, rules) do
    fixed = required(live)
    hints = if hint, do: List.wrap(elem(hint, 0)), else: Enum.map(fixed, &python_type(&1["type"]))
    count = Enum.count(fixed, &(&1["kind"] != "keyword_only"))
    keys = for p <- fixed, p["kind"] == "keyword_only", do: p["name"]

    branches =
      for row <- rows do
        with [%{"parameters" => params, "alternatives" => out}] <- row["signatures"],
             {:ok, bound} <- bind_stub(params, count, keys, rules) do
          if Enum.any?(Enum.zip(bound, hints), &disjoint?/1) do
            :disjoint
          else
            inputs =
              Enum.with_index(bound, fn p, i ->
                input_domain(p["alternatives"], Enum.at(hints, i), preferences)
              end)

            {inputs, domain(out, preferences)}
          end
        else
          :disjoint -> :disjoint
          _ -> :incompatible
        end
      end

    cond do
      length(rows) > 1 and not Enum.all?(rows, &(&1["overload"] == true)) ->
        {:error, "duplicate_stub_declaration"}

      :incompatible in branches ->
        {:error, "conflicting_stub_signature"}

      true ->
        case branches |> Enum.reject(&(&1 == :disjoint)) |> Enum.uniq() do
          [one] -> one
          [] -> {:error, "conflicting_type_policy"}
          _ -> {:error, "ambiguous_stub_overload"}
        end
    end
  end

  # These sets describe admitted Python values, not the spelling of a type.
  # An opaque arm can overlap anything. It can never exclude a signature.
  @accepts %{
    "str" => ["string"],
    "bytes" => ["bytes"],
    "int" => ["i64", "boolean"],
    "bool" => ["boolean"],
    "float" => ["float", "i64", "boolean"],
    "None" => ["null"]
  }
  defp disjoint?({%{"alternatives" => [_ | _] = arms}, type})
       when type in ~w(string bytes boolean float i64) do
    Enum.all?(arms, fn arm -> Map.has_key?(@accepts, arm) and type not in @accepts[arm] end)
  end

  defp disjoint?(_), do: false

  defp option_arms(%{"alternatives" => arms}), do: arms
  defp option_arms(%{"type" => %{"alternatives" => arms}}), do: arms
  defp option_arms(%{"type" => "unknown"}), do: []

  defp option_arms(%{"type" => type}),
    do: if(python_type(type) == "i64", do: ["int"], else: [:unsupported])

  defp option_supported?(p, rules) do
    case Map.fetch(rules, p["name"]) do
      :error ->
        true

      {:ok, rule} ->
        arms = option_arms(p)
        arms == [] or ("int" in arms and (not match?([_, _, nil], rule) or "None" in arms))
    end
  end

  defp input_domain(arms, hint, preferences) do
    cond do
      hint && Enum.any?(arms, &(hint in Map.get(@accepts, &1, []))) ->
        hint

      length(arms) > 1 ->
        case Enum.uniq(
               for {arm, type} <- preferences, arm in arms, @python[arm] == type, do: type
             ) do
          [type] -> type
          _ -> :unsupported
        end

      true ->
        domain(arms, preferences)
    end
  end

  # A checked Any projection is explicit. Never choose one output arm.
  defp domain([], _), do: nil

  defp domain(["Any"], preferences),
    do: if({"Any", "json"} in preferences, do: "json", else: :unsupported)

  defp domain([name], _), do: Map.get(@python, name, :unsupported)
  defp domain(_, _), do: :unsupported

  defp required(params) do
    for p <- params,
        p["kind"] not in ["var_positional", "var_keyword"],
        p["default"]["status"] == "missing",
        do: p
  end

  # Match the native invocation, including omitted defaults. No option is
  # required, so each surviving signature must cover every exposed subset.
  defp bind_stub(params, count, keys, rules) do
    {prefix, rest} = Enum.split(params, count)
    available = Enum.filter(rest, &keyword_slot?/1) |> Map.new(&{&1["name"], &1})
    allowed = keys ++ Map.keys(rules)

    cond do
      Enum.any?(params, &(&1["kind"] in ["var_positional", "var_keyword"])) ->
        :incompatible

      length(prefix) != count or Enum.any?(prefix, &(&1["kind"] == "keyword_only")) ->
        :disjoint

      Enum.any?(keys, &(not Map.has_key?(available, &1))) ->
        :disjoint

      Enum.any?(required(rest), &(&1["name"] not in allowed or not keyword_slot?(&1))) ->
        :disjoint

      Enum.any?(required(rest), &(&1["name"] not in keys)) ->
        :incompatible

      Enum.any?(Map.keys(rules), fn name ->
        not Map.has_key?(available, name) or not option_supported?(available[name], rules)
      end) ->
        :incompatible

      true ->
        {:ok, prefix ++ Enum.map(keys, &Map.fetch!(available, &1))}
    end
  end

  defp keyword_slot?(%{"kind" => "keyword_only"}), do: true

  defp keyword_slot?(%{"kind" => "positional_or_keyword", "name" => name}),
    do: not String.starts_with?(name, "__") or String.ends_with?(name, "__")

  defp keyword_slot?(_), do: false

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
        live =
          case p["type"] do
            %{"alternatives" => arms} -> input_domain(arms, h || t, [])
            other -> python_type(other)
          end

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
        inputs == [nil] and is_nil(output) ->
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

        ir =
          OperationIR.linked(lang, lib, symbol, adapter, parameters, output, errors, %{
            adapter: adapter,
            definition: Map.take(item, ~w(origin declared_in declared_name)),
            args: item["args"],
            reader_default: item["reader_default"],
            result: item["result"],
            keywords: keywords,
            signature: item["signature"] || item["signatures"]
          })

        ir = if adapter == :reader, do: put_in(ir.semantic[:output_limit], 262_144), else: ir

        Map.merge(base, %{
          reason: nil,
          projection: OperationIR.linked_projection(ir, name, digest, evidence, base.doc)
        })

      reason ->
        Map.merge(base, %{reason: reason, projection: nil})
    end
  end

  defp fixed_parameters(:python, item, input) do
    params = required(hd(item["signatures"])["parameters"])
    true = length(params) == length(List.wrap(input))
    Enum.zip_with(params, List.wrap(input), fn p, t -> OperationIR.required(p["name"], t) end)
  end

  defp fixed_parameters(:rust, _, input) do
    Enum.with_index(List.wrap(input), fn t, i -> OperationIR.required("arg#{i}", t) end)
  end

  defp reviewed_options(_, _, rules, _) when rules == %{}, do: []

  defp reviewed_options(
         %{"signatures" => [%{"parameters" => params}]},
         {_, _, adapter},
         rules,
         constants
       )
       when is_map(rules) and map_size(rules) < 64 and adapter == :direct do
    options =
      for %{"name" => key, "kind" => kind, "default" => %{"status" => status}} = param <- params,
          kind in ["positional_or_keyword", "keyword_only"],
          status in ["present_unknown", "literal"],
          option_supported?(param, rules),
          Map.has_key?(rules, key) do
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

  defp reviewed_options(_, _, _, _), do: raise(ArgumentError, "unsupported keyword policy")
end
