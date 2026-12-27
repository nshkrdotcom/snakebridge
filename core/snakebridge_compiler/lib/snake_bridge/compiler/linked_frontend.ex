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
                for source <- m["unprojected_imports"] || [] do
                  name = List.last(String.split(source, "::"))

                  public =
                    if Regex.match?(~r/^[A-Za-z_][A-Za-z0-9_]*$/, name),
                      do: m["namespace"] <> "::" <> name

                  %{
                    public_path: public,
                    source: source,
                    kind: "unknown",
                    reason: "unresolved_public_import"
                  }
                end

              Map.merge(m["resolution"], Map.take(m, ~w(namespace sources)))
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
        |> Enum.flat_map(&Compiler.Raster.expand(&1, inventory))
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

    scopes =
      if language == :rust,
        do: Map.keys(policy),
        else:
          Enum.uniq(
            Map.keys(Map.get(policy, :alternatives, %{})) ++
              Map.keys(Map.get(policy, :conversions, %{}))
          )

    names = Enum.map(modules, &(&1["namespace"] || &1["root"]))

    if scopes -- names == [] and Enum.all?(overrides, &MapSet.member?(routes, &1)),
      do: {:ok, rows},
      else: {:error, :unknown_override}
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
                case stub_types(stubs[route], sig, get_in(policy, [:alternatives, lib]) || []) do
                  {:error, reason} ->
                    reason

                  stub ->
                    python_shape(
                      sig,
                      get_in(policy, [:types, route]),
                      stub,
                      get_in(policy, [:conversions, lib])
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

      rules = get_in(policy, [:keywords, route]) || %{}
      opts = reviewed_options(item, shape, rules, constants)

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
      owner = item["owner"]
      parts = if owner, do: [hd(String.split(owner, "<")), item["name"]], else: [item["name"]]
      symbol = Enum.join(prefix ++ parts, "::")
      route = lib <> "::" <> symbol
      name = Enum.map_join(parts, "_", &Macro.underscore/1)

      shape =
        cond do
          item["restricted"] ->
            "conditional_or_restricted"

          not Regex.match?(
            ~r/\A[a-z][a-z0-9_]*(?:::[A-Za-z][A-Za-z0-9_]*)*::[a-z][a-z0-9_]*\z/,
            route
          ) ->
            "unsupported_identifier"

          true ->
            rust_shape(item, Map.get(policy, ns, :owned))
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
  defp stub_types(nil, _, _), do: nil

  defp stub_types(rows, live, preferences) do
    if length(rows) > 1 and not Enum.all?(rows, &(&1["overload"] == true)) do
      {:error, "duplicate_stub_declaration"}
    else
      case Enum.uniq(Enum.map(rows, &stub_signature(&1, live, preferences))) do
        [one] -> one
        _ -> {:error, "ambiguous_stub_overload"}
      end
    end
  end

  defp stub_signature(
         %{"signatures" => [%{"parameters" => [first | _] = params, "alternatives" => out}]},
         %{"parameters" => runtime},
         preferences
       ) do
    if length(params) == length(runtime) and Enum.zip(params, runtime) |> Enum.all?(&same_slot?/1) do
      {choose(first["alternatives"], preferences), choose(out, preferences)}
    else
      {:error, "conflicting_stub_signature"}
    end
  end

  defp stub_signature(_, _, _), do: {:error, "unsupported_stub_signature"}

  defp same_slot?({stub, live}) do
    name = stub["name"]

    legacy =
      stub["kind"] == "positional_or_keyword" and String.starts_with?(name, "__") and
        not String.ends_with?(name, "__")

    kind = if legacy, do: "positional_only", else: stub["kind"]

    kind == live["kind"] and (kind == "positional_only" or name == live["name"]) and
      stub["default"]["status"] == "missing" == (live["default"]["status"] == "missing")
  end

  defp choose([], _), do: nil
  defp choose([single], _) when is_map_key(@python, single), do: @python[single]

  defp choose(choices, preferences) do
    Enum.find_value(preferences, :unsupported, fn {name, type} -> if name in choices, do: type end)
  end

  defp python_shape(%{"parameters" => [first | rest], "returns" => out}, hint, stub, conversion) do
    optional =
      Enum.all?(
        rest,
        &(&1["kind"] in ["var_keyword", "var_positional"] or
            &1["default"]["status"] in ["literal", "present_unknown"])
      )

    {a, b} = hint || {nil, nil}
    {x, y} = stub || {nil, nil}
    input = resolve(first["type"], x, a)
    output = resolve(out, y, b)

    cond do
      first["kind"] not in ["positional_only", "positional_or_keyword"] or not optional ->
        "requires_one_positional_argument"

      conversion == "compression" and hint != nil ->
        "conflicting_type_policy"

      :conflict in [input, output] ->
        "conflicting_type_policy"

      conversion == "compression" or (conversion == "image" and input == :unsupported) ->
        specialize(conversion, [first | rest], out)

      conversion == "deserialize_json" and {input, output} == {"bytes", "json"} ->
        {"json_bytes", "json", :deserialize_json}

      input == "bytes" and (output == "bytes" or (first["type"] == "unknown" and x == nil)) ->
        "requires_reviewed_byte_conversion"

      input not in ~w(string bytes boolean float i64 json) or
          output not in ~w(string bytes boolean float i64 json) ->
        "unsupported_or_missing_type"

      true ->
        {input, output, :direct}
    end
  end

  defp python_shape(_, _, _, _), do: "requires_one_positional_argument"

  # A policy selects a family of call shapes, never a symbol.
  defp specialize(
         "compression",
         [
           %{"name" => "data", "type" => "unknown"},
           %{"name" => "compresslevel", "kind" => "positional_or_keyword"},
           %{"name" => "mtime", "kind" => "keyword_only"}
         ],
         "unknown"
       ),
       do: {"bytes", "bytes", :direct}

  defp specialize(
         "compression",
         [%{"name" => "filename"}, %{"name" => "mode", "default" => %{"value" => "rb"}} | _],
         "unknown"
       ),
       do: {"reader", "bytes", :reader}

  defp specialize(
         "image",
         [
           %{"type" => %{"identity" => ["StrOrBytesPath | IO[bytes]"]}},
           %{"name" => "mode"},
           %{"name" => "formats", "kind" => "positional_or_keyword"}
         ],
         %{"identity" => ["ImageFile.ImageFile"]}
       ),
       do: {"bmp", "list", :dimensions}

  defp specialize(_, _, _), do: "unsupported_conversion_signature"

  defp resolve(live, stub, hint) do
    case [python_type(live), stub, hint] |> Enum.reject(&is_nil/1) |> Enum.uniq() do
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
           "result" => "ImageResult<ImageFormat>",
           "generic" => false
         },
         :image
       ),
       do: {"bytes", "string", :mime_type}

  defp rust_shape(
         %{"owner" => owner, "result" => owner, "args" => args, "generic" => false},
         :reader
       )
       when is_binary(owner) and
              args in [["R"], ["R", "Compression"], ["R", "crate::Compression"]] do
    if String.ends_with?(owner, "<R>"),
      do: {"bytes", "bytes", :reader},
      else: "unsupported_reader"
  end

  defp rust_shape(
         %{
           "owner" => "ImageReader<R>",
           "args" => ["self"],
           "result" => "ImageResult<(u32,u32)>",
           "generic" => false
         },
         :image
       ),
       do: {"bmp", "list", :dimensions}

  defp rust_shape(%{"owner" => nil, "args" => [arg], "result" => out, "generic" => false}, _) do
    case Static.owned_types(arg, out) do
      nil -> "unsupported_owned_types"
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
            adapter != :direct or String.starts_with?(item["result"], "Result<") -> :foreign_error
            true -> :infallible
          end

        semantics = %{
          input: input,
          output: output,
          errors: errors,
          conversion: adapter,
          slot: primary_slot(item),
          parameters: opts
        }

        semantics =
          if adapter == :reader, do: Map.put(semantics, :output_limit, 262_144), else: semantics

        ir = %OperationIR{
          language: lang,
          origin: %{status: :declared, family: lib},
          item: symbol,
          projection: to_string(adapter),
          kind: :call,
          abi: "owned/1",
          semantic: semantics,
          lowering: %{
            adapter: adapter,
            args: item["args"],
            result: item["result"],
            signature: item["signature"] || item["signatures"]
          }
        }

        Map.merge(base, %{
          reason: nil,
          projection: %{
            doc: base.doc,
            evidence: evidence,
            ir: ir,
            source: digest,
            name: name,
            arity: 2,
            fixed: ["arg"]
          }
        })

      reason ->
        Map.merge(base, %{reason: reason, projection: nil})
    end
  end

  defp primary_slot(%{"signatures" => [%{"parameters" => [%{"name" => key} | _]}]})
       when is_binary(key), do: key

  defp primary_slot(_), do: "value"

  defp reviewed_options(_, _, rules, _) when rules == %{}, do: []

  defp reviewed_options(
         %{"signatures" => [%{"parameters" => [_ | params]}]},
         {_, _, adapter},
         rules,
         constants
       )
       when is_map(rules) and map_size(rules) < 64 and adapter == :direct do
    options =
      for %{"name" => key, "kind" => kind, "default" => %{"status" => status}} = param <- params,
          kind in ["positional_or_keyword", "keyword_only"],
          status in ["present_unknown", "literal"],
          param["type"] in ["unknown", "integer", "int"],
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

        unless is_integer(low) and is_integer(high) and low <= high and
                 low >= -9_223_372_036_854_775_808 and high <= 9_223_372_036_854_775_807,
               do: raise(ArgumentError, "invalid integer range for #{key}")

        %{name: key, required: false, min: low, max: high, nullable: nullable}
      end

    if length(options) != map_size(rules), do: raise(ArgumentError, "unverified optional keyword")
    options
  end

  defp reviewed_options(_, _, _, _), do: raise(ArgumentError, "unsupported keyword policy")
end
