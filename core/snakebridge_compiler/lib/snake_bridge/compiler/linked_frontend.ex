defmodule SnakeBridge.Compiler.LinkedFrontend do
  @moduledoc """
  Lower observed declarations to the linked, one-argument ABI.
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
              Map.merge(m["resolution"], Map.take(m, ~w(namespace sources unprojected_imports)))
            end),
          else: "runtime_observation"
        ),
      "coverage" =>
        if(language == :python,
          do: "module_preferred",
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
    rows = Enum.flat_map(modules, &candidates(language, &1, policy))
    routes = MapSet.new(rows, & &1.route)
    overrides = Map.keys(Map.get(policy, :types, %{})) ++ Map.keys(Map.get(policy, :rename, %{}))

    scopes =
      if language == :rust,
        do: Map.keys(policy),
        else: Map.keys(Map.get(policy, :alternatives, %{}))

    names = Enum.map(modules, &(&1["namespace"] || &1["root"]))

    if scopes -- names == [] and Enum.all?(overrides, &MapSet.member?(routes, &1)),
      do: {:ok, rows},
      else: {:error, :unknown_override}
  end

  @impl true
  def emit(module, rows, id), do: Static.emit_plan(module, rows, id)

  @python %{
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

    for item <- symbols do
      route = item["identity"]
      name = Map.get(Map.get(policy, :rename, %{}), route, List.last(route))

      shape =
        case item do
          %{
            "identity" => [^lib, symbol],
            "kind" => "call",
            "activity" => "sync",
            "signatures" => [sig]
          } ->
            if Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\z/, lib) and
                 Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, symbol) do
              types =
                get_in(policy, [:types, route]) ||
                  stub_types(stubs[route], sig, get_in(policy, [:alternatives, lib]))

              python_shape(sig, types)
            else
              "unsupported_identifier"
            end

          _ ->
            "requires_sync_module_function"
        end

      row(:python, lib, List.last(route), route, name, digest, item, shape)
    end
  end

  defp candidates(
         :rust,
         %{"namespace" => ns, "source_sha256" => digest, "items" => items},
         policy
       ) do
    [lib | prefix] = String.split(ns, "::")

    for item <- items do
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

      row(:rust, lib, symbol, route, name, digest, item, shape)
    end
  end

  # A stub may narrow an untyped live callable. It never contributes a route.
  defp stub_types(
         [%{"signatures" => [%{"parameters" => [first | rest], "alternatives" => out}]}],
         %{"parameters" => [_ | runtime]},
         preferences
       )
       when is_list(preferences) and length(rest) == length(runtime) do
    compatible =
      first["kind"] in ["positional_only", "positional_or_keyword"] and
        Enum.all?(
          rest,
          &(&1["kind"] in ["var_keyword", "var_positional"] or
              &1["default"]["status"] == "present_unknown")
        )

    if compatible do
      choose = fn choices ->
        Enum.find_value(preferences, fn {name, type} -> if name in choices, do: type end)
      end

      {choose.(first["alternatives"]), choose.(out)}
    end
  end

  defp stub_types(_, _, _), do: nil

  defp python_shape(%{"parameters" => [first | rest], "returns" => out}, hint) do
    optional =
      Enum.all?(
        rest,
        &(&1["kind"] in ["var_keyword", "var_positional"] or &1["default"]["status"] == "literal")
      )

    inferred = {python_type(first["type"]), python_type(out)}
    {input, output} = hint || inferred

    cond do
      first["kind"] not in ["positional_only", "positional_or_keyword"] or not optional ->
        "requires_one_positional_argument"

      input not in ~w(string bytes boolean float i64 json) or
          output not in ~w(string bytes boolean float i64 json) ->
        "unsupported_or_missing_type"

      hint && (first["type"] != "unknown" or out != "unknown") ->
        "conflicting_type_policy"

      true ->
        {input, output, :direct}
    end
  end

  defp python_shape(_, _), do: "requires_one_positional_argument"
  defp python_type(%{"kind" => "python", "identity" => [type]}), do: @python[type]
  defp python_type(_), do: nil

  defp rust_shape(
         %{"owner" => nil, "args" => [input], "result" => "Result<T>", "generic" => true},
         :deserialize_json
       )
       when input in ["&[u8]", "&str"] do
    {if(input == "&str", do: "string", else: "bytes"), "string", :deserialize_json}
  end

  defp rust_shape(
         %{
           "owner" => nil,
           "args" => ["&[u8]"],
           "result" => "ImageResult<ImageFormat>",
           "generic" => false
         },
         :mime_type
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

  defp rust_shape(%{"owner" => nil, "args" => [arg], "result" => out, "generic" => false}, _) do
    case Static.owned_types(arg, out) do
      nil -> "unsupported_owned_types"
      {input, output} -> {input, output, :direct}
    end
  end

  defp rust_shape(_, _), do: "unsupported_native_signature"

  defp row(lang, lib, symbol, route, name, digest, item, shape) do
    shape =
      if Compiler.name?(name) and byte_size(lib) <= 256 and byte_size(symbol) <= 256,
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

        semantics = %{input: input, output: output, errors: errors, conversion: adapter}

        semantics =
          if adapter == :reader, do: Map.put(semantics, :output_limit, 262_144), else: semantics

        ir = %OperationIR{
          language: lang,
          origin: %{status: :declared, family: lib},
          item: symbol,
          projection: "unary",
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
          projection: %{ir: ir, source: digest, name: name, arity: 2, fixed: ["arg"]}
        })

      reason ->
        Map.merge(base, %{reason: reason, projection: nil})
    end
  end
end
