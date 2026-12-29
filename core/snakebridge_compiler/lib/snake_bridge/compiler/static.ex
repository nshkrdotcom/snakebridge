defmodule SnakeBridge.Compiler.Static do
  @moduledoc "General deterministic compiler for reviewed linked exports (Phase 3)."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.SemanticIR

  @primitives %{
    "unit" => "nil",
    "boolean" => "boolean()",
    "i8" => "integer()",
    "i16" => "integer()",
    "i32" => "integer()",
    "i64" => "integer()",
    "u8" => "non_neg_integer()",
    "u16" => "non_neg_integer()",
    "u32" => "non_neg_integer()",
    "u64" => "non_neg_integer()",
    "f32" => "float()",
    "f64" => "float()",
    "string" => "String.t()",
    "bytes" => "Snakepit.Core.Value.Bytes.t()",
    "json" => "term()"
  }

  @rust_owned %{
    "()" => "unit",
    "bool" => "boolean",
    "i8" => "i8",
    "i16" => "i16",
    "i32" => "i32",
    "i64" => "i64",
    "u8" => "u8",
    "u16" => "u16",
    "u32" => "u32",
    "u64" => "u64",
    "f32" => "f32",
    "f64" => "f64",
    "String" => "string",
    "Vec<u8>" => "bytes",
    "Vec<i64>" => %{"list" => "i64"},
    "serde_json::Value" => "json",
    "Value" => "json"
  }

  @rust_inputs Map.merge(@rust_owned, %{
                 "&str" => "string",
                 "&'static str" => "string",
                 "&[u8]" => "bytes",
                 "&serde_json::Value" => "json",
                 "&Value" => "json"
               })

  @doc "Return true when the wire output type produces a Handle (directly or optionally)."
  def returns_handle?(%{"handle" => _}), do: true
  def returns_handle?(%{"option" => %{"handle" => _}}), do: true
  def returns_handle?(_), do: false

  @doc "Return true when any type descriptor contains a Handle."
  def contains_handle?(%{"handle" => _}), do: true
  def contains_handle?(%{"list" => elem}), do: contains_handle?(elem)
  def contains_handle?(%{"map" => val}), do: contains_handle?(val)
  def contains_handle?(%{"option" => inner}), do: contains_handle?(inner)

  def contains_handle?(%{"tuple" => elems}) when is_list(elems),
    do: Enum.any?(elems, &contains_handle?/1)

  def contains_handle?(%{"record" => fields}) when is_list(fields),
    do: Enum.any?(fields, &contains_handle?(&1["type"]))

  def contains_handle?(%{"variant" => cases}) when is_map(cases),
    do: Enum.any?(cases, fn {_, v} -> contains_handle?(v) end)

  def contains_handle?(_), do: false

  @doc "Format an Elixir typespec string for any closed wire type."
  def typespec(t) when is_binary(t), do: Map.fetch!(@primitives, t)
  def typespec(%{"json_document" => repr}), do: typespec(repr)
  def typespec(%{"handle" => _}), do: "Snakepit.Core.Handle.t()"
  def typespec(%{"list" => elem}), do: "[#{typespec(elem)}]"
  def typespec(%{"map" => val}), do: "%{optional(String.t()) => #{typespec(val)}}"

  def typespec(%{"tuple" => elems}),
    do: "[#{Enum.map_join(Enum.uniq(Enum.map(elems, &typespec/1)), " | ", & &1)}]"

  def typespec(%{"option" => inner}), do: "#{typespec(inner)} | nil"
  def typespec(%{"record" => _}), do: "map()"
  def typespec(%{"enum" => %{"repr" => repr}}), do: typespec(repr)
  def typespec(%{"flags" => _}), do: "non_neg_integer()"
  def typespec(%{"variant" => _}), do: "map()"

  @doc "Resolve a Rust input type string (with optional resource map) to a closed wire type."
  def rust_input_type(type_str, resources \\ %{}) do
    trimmed = String.trim(type_str)

    cond do
      trimmed == "std::io::Cursor<Vec<u8>>" ->
        {:ok, "bytes"}

      Map.has_key?(@rust_inputs, trimmed) ->
        {:ok, Map.fetch!(@rust_inputs, trimmed)}

      String.starts_with?(trimmed, "&mut ") ->
        inner = String.trim_leading(trimmed, "&mut ")

        case lookup_resource(inner, resources) do
          {:ok, kind, _} -> {:ok, %{"handle" => kind}, :borrow_mut}
          :error -> :error
        end

      String.starts_with?(trimmed, "&") ->
        inner = trimmed |> String.trim_leading("&") |> strip_lifetime()

        case lookup_resource(inner, resources) do
          {:ok, kind, _} -> {:ok, %{"handle" => kind}, :borrow}
          :error -> :error
        end

      match?({:ok, _, _}, lookup_resource(trimmed, resources)) ->
        {:ok, kind, _} = lookup_resource(trimmed, resources)
        {:ok, %{"handle" => kind}, :consume}

      String.starts_with?(trimmed, "Option<") and String.ends_with?(trimmed, ">") ->
        inner = slice_generic(trimmed, "Option<")

        case rust_input_type(inner, resources) do
          {:ok, wire} -> {:ok, %{"option" => wire}}
          _ -> :error
        end

      String.starts_with?(trimmed, "Vec<") and String.ends_with?(trimmed, ">") ->
        inner = slice_generic(trimmed, "Vec<")

        if inner == "u8" do
          {:ok, "bytes"}
        else
          case rust_input_type(inner, resources) do
            {:ok, wire} -> {:ok, %{"list" => wire}}
            _ -> :error
          end
        end

      true ->
        :error
    end
  end

  @doc "Resolve a Rust return type string (with optional resource map) to `{:ok, wire_type, info}`."
  def rust_output_type(type_str, resources \\ %{}) do
    trimmed = String.trim(type_str)

    if String.starts_with?(trimmed, "Result<") and String.ends_with?(trimmed, ">") do
      inner = slice_generic(trimmed, "Result<")
      ok_str = first_generic_arg(inner)

      case rust_non_result_output(ok_str, resources) do
        {:ok, wire, info} -> {:ok, wire, Map.put(info, :fallible, true)}
        :error -> :error
      end
    else
      case rust_non_result_output(trimmed, resources) do
        {:ok, wire, info} -> {:ok, wire, Map.put(info, :fallible, false)}
        :error -> :error
      end
    end
  end

  defp rust_non_result_output("&'static str", _resources) do
    {:ok, "string", %{static_str: true, resource: nil, option: false, tuple: nil}}
  end

  defp rust_non_result_output(trimmed, resources) do
    cond do
      Map.has_key?(@rust_owned, trimmed) ->
        {:ok, Map.fetch!(@rust_owned, trimmed),
         %{static_str: false, resource: nil, option: false, tuple: nil}}

      match?({:ok, _, _}, lookup_resource(trimmed, resources)) ->
        {:ok, kind, rust_ty} = lookup_resource(trimmed, resources)

        {:ok, %{"handle" => kind},
         %{static_str: false, resource: {kind, rust_ty}, option: false, tuple: nil}}

      String.starts_with?(trimmed, "Option<") and String.ends_with?(trimmed, ">") ->
        inner = slice_generic(trimmed, "Option<")

        case rust_non_result_output(inner, resources) do
          {:ok, wire, info} ->
            {:ok, %{"option" => wire}, %{info | option: true}}

          :error ->
            :error
        end

      String.starts_with?(trimmed, "Vec<") and String.ends_with?(trimmed, ">") ->
        inner = slice_generic(trimmed, "Vec<")

        if inner == "u8" do
          {:ok, "bytes", %{static_str: false, resource: nil, option: false, tuple: nil}}
        else
          case rust_non_result_output(inner, resources) do
            {:ok, wire, %{resource: nil}} ->
              {:ok, %{"list" => wire},
               %{static_str: false, resource: nil, option: false, tuple: nil}}

            _ ->
              :error
          end
        end

      String.starts_with?(trimmed, "(") and String.ends_with?(trimmed, ")") and trimmed != "()" ->
        inner = String.slice(trimmed, 1, String.length(trimmed) - 2)
        parts = split_top_level(inner, ?,)

        resolved =
          Enum.map(parts, fn p ->
            case rust_non_result_output(p, resources) do
              {:ok, wire, %{resource: nil}} -> {:ok, wire}
              _ -> :error
            end
          end)

        if parts != [] and Enum.all?(resolved, &match?({:ok, _}, &1)) do
          wires = Enum.map(resolved, fn {:ok, w} -> w end)

          {:ok, %{"tuple" => wires},
           %{static_str: false, resource: nil, option: false, tuple: wires}}
        else
          :error
        end

      true ->
        :error
    end
  end

  defp lookup_resource(name, resources) when is_map(resources) do
    short = name |> String.split("<") |> hd() |> String.split("::") |> List.last()

    case Map.get(resources, name) || Map.get(resources, short) do
      %{"kind" => kind, "rust_type" => rust_ty} -> {:ok, kind, rust_ty}
      %{kind: kind, rust_type: rust_ty} -> {:ok, kind, rust_ty}
      _ -> :error
    end
  end

  defp strip_lifetime(s) do
    case Regex.run(~r/\A'[A-Za-z0-9_]+\s+(.+)\z/, s) do
      [_, rest] -> String.trim(rest)
      _ -> String.trim(s)
    end
  end

  defp slice_generic(str, prefix) do
    pre_len = String.length(prefix)
    String.slice(str, pre_len, String.length(str) - pre_len - 1) |> String.trim()
  end

  defp first_generic_arg(inner), do: inner |> split_top_level(?,) |> hd() |> String.trim()

  defp split_top_level(text, sep) do
    {parts, acc, _} =
      text
      |> String.to_charlist()
      |> Enum.reduce({[], [], 0}, fn
        ch, {parts, acc, 0} when ch == sep ->
          {[acc |> Enum.reverse() |> List.to_string() |> String.trim() | parts], [], 0}

        ch, {parts, acc, d} when ch in [?<, ?(, ?[] ->
          {parts, [ch | acc], d + 1}

        ch, {parts, acc, d} when ch in [?>, ?), ?]] ->
          {parts, [ch | acc], max(d - 1, 0)}

        ch, {parts, acc, d} ->
          {parts, [ch | acc], d}
      end)

    [acc |> Enum.reverse() |> List.to_string() |> String.trim() | parts]
    |> Enum.reverse()
    |> Enum.reject(&(&1 == ""))
  end

  def fallible?(out) when is_binary(out),
    do: String.starts_with?(String.trim(out), "Result<")

  def fallible?(_), do: false

  @doc false
  def direct_types(args, out, resources \\ %{}) do
    with {:ok, output, out_info} <- rust_output_type(out, resources),
         true <- emitted_output?(output),
         true <- length(args) <= 64,
         parsed = Enum.map(args, &rust_input_type(&1, resources)),
         true <- Enum.all?(parsed, &(&1 != :error)),
         true <- Enum.all?(args, &emitted_arg?/1) do
      inputs =
        Enum.map(parsed, fn
          {:ok, wire} -> {wire, nil}
          {:ok, wire, mode} -> {wire, mode}
        end)

      {:ok, inputs, output, out_info}
    else
      _ -> nil
    end
  end

  # Rust container codecs require a concrete CopyValue implementation.
  defp emitted_arg?("Option<" <> _ = arg),
    do: Map.has_key?(@rust_owned, slice_generic(arg, "Option<"))

  defp emitted_arg?("Vec<" <> _ = arg), do: Map.has_key?(@rust_owned, slice_generic(arg, "Vec<"))
  defp emitted_arg?(_), do: true
  defp emitted_output?(%{"option" => %{"handle" => _}}), do: true
  defp emitted_output?(%{"option" => t}), do: copy_value?(t)
  defp emitted_output?(%{"list" => t}), do: copy_value?(t)
  defp emitted_output?(%{"tuple" => ts}), do: Enum.all?(ts, &copy_value?/1)
  defp emitted_output?(_), do: true
  defp copy_value?(t), do: t in Map.values(@rust_owned)

  defp emit(module, language, plan) do
    entries =
      for %{name: name, ir: ir, source: digest} = projection <- plan do
        identity = SemanticIR.identity(ir)

        base = %{
          "name" => name,
          "source_sha256" => digest,
          "library" => ir.origin.family,
          "symbol" => ir.item,
          "keywords" => ir.lowering.keywords,
          "parameters" => ir.semantic.parameters,
          "output" => ir.semantic.output,
          "language" => language,
          "binding_id" => identity.binding_id,
          "ref" => Compiler.reference(identity)
        }

        base =
          if ir.kind != :call,
            do: Map.put(base, "call_kind", to_string(ir.kind)),
            else: base

        base =
          case Map.get(ir.lowering, :members) do
            %{"receiver_type" => rt} when is_binary(rt) -> Map.put(base, "receiver_type", rt)
            _ -> base
          end

        base =
          case ir.lowering.members do
            %{"read_limit" => max} -> Map.put(base, "read_limit", max)
            _ -> base
          end

        base =
          case Map.get(ir.lowering, :members) do
            %{"finalizer" => fin} when is_binary(fin) -> Map.put(base, "finalizer", fin)
            _ -> base
          end

        Map.merge(base, Map.get(projection, :evidence, %{}))
      end

    exports = Compiler.Identity.ordered_json(entries)

    render = fn %{entry: e, doc: doc, arity: base} = projection ->
      result = if returns_handle?(e["output"]), do: :handle, else: :copy
      {fixed, optional} = Enum.split_with(e["parameters"], & &1.required)
      names = Enum.map(optional, & &1.name)
      args = Enum.with_index(fixed, fn rule, i -> {rule.name, "arg#{i}"} end)

      slots =
        "%{" <>
          Enum.map_join(args, ", ", fn {key, v} ->
            inspect(key) <> " => " <> v
          end) <> "}"

      required = Enum.map_join(args, "", fn {_, v} -> ", " <> v end)
      required_types = Enum.map_join(fixed, "", &(", " <> typespec(&1.type)))

      Enum.map_join(Compiler.arities(projection), "\n", fn arity ->
        {params, types, options} =
          if arity > base,
            do: {", options", ", map() | list()", ", options, #{inspect(names)}"},
            else: {"", "", ""}

        Compiler.wrapper(
          e["name"],
          "ctx" <> required <> params,
          required_types <> types,
          typespec(e["output"]),
          String.trim("Call #{e["library"]}.#{e["symbol"]}.\n\n" <> doc),
          "SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots}, #{inspect(result)}#{options})"
        )
      end)
    end

    rows = Enum.zip_with(plan, entries, &Map.put(&1, :entry, &2))

    header = "def digest(), do: " <> inspect(hash(exports))
    artifact = Compiler.artifact(module, rows, header, render)
    {%{artifact | source: IO.iodata_to_binary(Code.format_string!(artifact.source))}, exports}
  end

  defp hash(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  @doc false
  def emit_plan(module, rows, evidence_id) do
    rows = Enum.sort_by(rows, & &1.name)
    language = to_string(hd(rows).ir.language)
    {artifact, exports} = emit(module, language, rows)
    entries = JSON.decode!(exports)

    native =
      if language == "rust" do
        plans =
          Map.new(rows, fn %{ir: ir} ->
            {SemanticIR.identity(ir).binding_id, ir}
          end)

        [
          %{
            path: module <> "/main.rs",
            source: dispatch(exports, fn e -> Map.fetch!(plans, e["binding_id"]) end)
          }
        ]
      else
        []
      end

    guest = [%{path: module <> "/exports.json", source: exports} | native]

    {:ok,
     %{
       elixir: [artifact],
       guest: guest,
       bindings: Map.new(entries, &{&1["ref"], &1["binding_id"]}),
       interfaces: Enum.sort(Enum.map(entries, & &1["ref"])),
       generation_id: Compiler.Identity.digest({artifact.source, guest, evidence_id})
     }}
  end

  defp variant_name(kind) do
    kind
    |> String.split("_", trim: true)
    |> Enum.map_join("", &String.capitalize/1)
  end

  defp collect_resources(entries, lookup) do
    entries
    |> Enum.flat_map(fn e ->
      ir = lookup.(e)
      mono = ir.lowering.monomorphization || %{}
      Map.get(mono, :resources, [])
    end)
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp dispatch(exports, lookup) do
    entries = JSON.decode!(exports)
    resources = collect_resources(entries, lookup)

    resource_enum =
      if resources == [] do
        """
        enum ResourceSlot {}
        impl Resource for ResourceSlot {
            fn kind(&self) -> &'static str { match *self {} }
        }
        """
      else
        variants =
          Enum.map_join(resources, "\n", fn {kind, rust_ty} ->
            "    #{variant_name(kind)}(#{rust_ty}),"
          end)

        arms =
          Enum.map_join(resources, "\n", fn {kind, _} ->
            "            Self::#{variant_name(kind)}(_) => \"#{kind}\","
          end)

        """
        enum ResourceSlot {
        #{variants}
        }
        impl Resource for ResourceSlot {
            fn kind(&self) -> &'static str {
                match self {
        #{arms}
                }
            }
        }
        """
      end

    arms =
      for e <- entries do
        ir = lookup.(e)
        slots = JSON.encode!(Enum.map(e["parameters"], & &1["name"]))

        scoped =
          returns_handle?(e["output"]) or
            Enum.any?(e["parameters"], &contains_handle?(&1["type"]))

        body = emit_rust_call(e, ir)

        """
        Export {
            scoped: #{scoped},
            name: "#{e["name"]}",
            operation: "#{e["ref"]["operation_id"]}",
            interface: "#{e["ref"]["interface_id"]}",
            slots: &#{slots},
            call: |ctx, args, b| { #{body} },
        },
        """
      end

    """
    #![allow(irrefutable_let_patterns, unused_variables, dead_code)]
    use snakebridge_guest::linked::{CopyValue, Export, Resource, Table};
    #{resource_enum}
    static EXPORTS: &[Export<ResourceSlot>] = &[
    #{Enum.join(arms, "\n")}
    ];
    fn main() -> Result<(), &'static str> {
        snakepit_guest::serve(
            "#{hash(exports)}",
            &std::env::args().nth(1).ok_or("deployment")?,
            Table::new(EXPORTS)?,
        )
    }
    """
  end

  defp emit_rust_call(entry, ir) do
    mono = ir.lowering.monomorphization || %{}
    rust_args = ir.lowering.args || []
    params = entry["parameters"]
    out_info = Map.get(mono, :out_info, %{})
    impl_trait = Map.get(mono, :impl_trait)
    call_path = Map.get(mono, :rust_path, entry["library"] <> "::" <> entry["symbol"])
    method_name = Map.get(mono, :method_name)

    {decls, exprs} =
      params
      |> Enum.with_index()
      |> Enum.map(fn {param, idx} ->
        rust_ty = Enum.at(rust_args, idx)

        case {param["type"], out_info[:configure]} do
          {%{"record" => fields}, method} when is_binary(method) ->
            decode_record(fields, rust_ty, idx)

          _ ->
            decode_rust_arg(param, rust_ty, idx)
        end
      end)
      |> Enum.unzip()

    indexed = Enum.with_index(params)

    checks =
      for {%{"type" => %{"handle" => kind}} = p, i} <- indexed do
        "(args[#{i}], #{inspect(kind)}, #{p["mode"] in ["consume", "borrow_mut"]})"
      end

    preflight = if checks == [], do: [], else: ["ctx.check_args(&[#{Enum.join(checks, ", ")}])?;"]

    decls =
      preflight ++
        (Enum.zip(indexed, decls)
         |> Enum.sort_by(fn {{p, _}, _} ->
           cond do
             not is_map(p["type"]) or not Map.has_key?(p["type"], "handle") -> 0
             p["mode"] == "consume" -> 1
             true -> 2
           end
         end)
         |> Enum.map(&elem(&1, 1)))

    {decls, exprs} =
      if out_info[:writer],
        do:
          {decls ++ ["let mut sink = std::io::Cursor::new(Vec::<u8>::new());"],
           List.insert_at(exprs, 1, "&mut sink")},
        else: {decls, exprs}

    {decls, exprs} =
      case out_info[:configure] do
        method when is_binary(method) ->
          [recv, record] = exprs

          {decls ++ ["let mut configured = #{recv}; configured.#{method}(#{record});"],
           ["configured"]}

        _ ->
          {decls, exprs}
      end

    invoke_expr =
      cond do
        ir.kind == :method and is_binary(impl_trait) ->
          [recv | rest] = exprs
          "#{impl_trait}::#{method_name}(#{Enum.join([recv | rest], ", ")})"

        ir.kind == :method ->
          [recv | rest] = exprs
          "(#{recv}).#{method_name}(#{Enum.join(rest, ", ")})"

        true ->
          "#{call_path}(#{Enum.join(exprs, ", ")})"
      end

    call_stmt =
      if Map.get(out_info, :fallible, false) do
        "let out = #{invoke_expr}.map_err(|e| snakepit_guest::HandlerError::Foreign(e.to_string()))?;"
      else
        "let out = #{invoke_expr};"
      end

    encode_stmt =
      cond do
        limit = out_info[:read_limit] -> "snakebridge_guest::linked::bounded_read(out, #{limit})"
        out_info[:writer] -> "let () = out; sink.into_inner().write()"
        true -> encode_rust_result(entry["output"], out_info)
      end

    Enum.join(decls ++ [call_stmt, encode_stmt], "\n")
  end

  defp decode_record(fields, path, i) do
    assigns =
      Enum.map_join(fields, " ", fn %{"name" => k, "type" => %{"positive" => t, "max" => cap}} ->
        "let v = #{t}::read(fields.remove(\"#{k}\").ok_or(\"missing field\")?,b)?; if v == 0 || v > #{cap} { return Err(snakepit_guest::HandlerError::Foreign(\"limit outside policy\".into())); } a#{i}.#{k} = Some(v);"
      end)

    {"let mut fields = snakebridge_guest::linked::read_record_map(args[#{i}])?; let mut a#{i} = #{path}::default(); #{assigns} if !fields.is_empty() { return Err(\"unknown field\".into()); }",
     "a#{i}"}
  end

  defp decode_rust_arg(%{"type" => %{"enum" => %{"values" => values}}}, path, i) do
    arms = Enum.map_join(values, " ", fn variant -> "\"#{variant}\" => #{path}::#{variant}," end)

    {"let a#{i} = match snakebridge_guest::linked::text(args[#{i}])? { #{arms} _ => return Err(\"invalid enum\".into()) };",
     "a#{i}"}
  end

  defp decode_rust_arg(%{"type" => "bytes"}, "std::io::Cursor<Vec<u8>>", i) do
    {"let a#{i} = std::io::Cursor::new(Vec::<u8>::read(args[#{i}],b)?);", "a#{i}"}
  end

  defp decode_rust_arg(%{"type" => %{"json_document" => repr}}, rust_ty, idx) do
    {decl, arg} = decode_rust_arg(%{"type" => repr}, rust_ty, idx)
    bytes = if repr == "string", do: "#{arg}.as_bytes()", else: arg

    checked =
      if repr == "string",
        do: "std::str::from_utf8(&doc#{idx}).map_err(|_| \"utf8\")?",
        else: "&doc#{idx}"

    {"#{decl} let mut doc#{idx} = #{bytes}.to_vec(); snakebridge_guest::linked::signed_json(&mut doc#{idx})?;",
     checked}
  end

  defp decode_rust_arg(%{"type" => %{"handle" => kind}} = param, rust_ty, idx) do
    var = variant_name(kind)
    mode = Map.get(param, "mode", "borrow")

    case mode do
      "borrow_mut" ->
        {"let ResourceSlot::#{var}(ref mut a#{idx}) = *ctx.borrow_mut(args[#{idx}], \"#{kind}\")? else { return Err(\"handle kind\".into()); };",
         "a#{idx}"}

      "consume" ->
        {"let ResourceSlot::#{var}(a#{idx}) = ctx.take(args[#{idx}], \"#{kind}\")? else { return Err(\"handle kind\".into()); };",
         "a#{idx}"}

      _ ->
        expr =
          if kind == "buffer" and rust_ty == "&[u8]",
            do: "a#{idx}.as_slice()",
            else: "a#{idx}"

        {"let ResourceSlot::#{var}(ref a#{idx}) = *ctx.borrow(args[#{idx}], \"#{kind}\")? else { return Err(\"handle kind\".into()); };",
         expr}
    end
  end

  defp decode_rust_arg(%{"type" => "string"}, "&str", idx) do
    {"let a#{idx} = snakebridge_guest::linked::text(args[#{idx}])?;", "a#{idx}"}
  end

  defp decode_rust_arg(%{"type" => "bytes"}, "&[u8]", idx) do
    {"let a#{idx} = snakebridge_guest::linked::byte_slice(args[#{idx}], b)?;", "a#{idx}"}
  end

  defp decode_rust_arg(%{"type" => "json"}, rust_ty, idx)
       when rust_ty in ["&serde_json::Value", "&Value"] do
    {"let a#{idx} = snakebridge_guest::linked::Json::read(args[#{idx}], b)?;", "&a#{idx}"}
  end

  defp decode_rust_arg(%{"type" => "json"}, _, idx) do
    {"let a#{idx} = snakebridge_guest::linked::Json::read(args[#{idx}], b)?;", "a#{idx}"}
  end

  defp decode_rust_arg(%{"type" => %{"list" => _}}, rust_ty, idx) do
    inner = slice_generic(rust_ty, "Vec<")

    {"let a#{idx} = snakebridge_guest::linked::read_list::<#{inner}>(args[#{idx}], b)?;",
     "a#{idx}"}
  end

  defp decode_rust_arg(%{"type" => %{"option" => _}}, rust_ty, idx) do
    inner = slice_generic(rust_ty, "Option<")

    {"let a#{idx} = snakebridge_guest::linked::read_option::<#{inner}>(args[#{idx}], b)?;",
     "a#{idx}"}
  end

  defp decode_rust_arg(_, rust_ty, idx) do
    {"let a#{idx} = <#{rust_ty}>::read(args[#{idx}], b)?;", "a#{idx}"}
  end

  defp encode_rust_result(%{"handle" => kind}, _info) do
    "ctx.retain(ResourceSlot::#{variant_name(kind)}(out))"
  end

  defp encode_rust_result(%{"option" => %{"handle" => kind}}, _info) do
    "ctx.retain_option(out.map(ResourceSlot::#{variant_name(kind)}))"
  end

  defp encode_rust_result("string", %{static_str: true}) do
    "out.to_owned().write()"
  end

  defp encode_rust_result(%{"tuple" => elems}, _info) do
    parts = Enum.map_join(0..(length(elems) - 1), ", ", &"out.#{&1}.write()")
    "snakebridge_guest::linked::write_tuple(vec![#{parts}])"
  end

  defp encode_rust_result(%{"list" => _}, _info) do
    "snakebridge_guest::linked::write_list(out)"
  end

  defp encode_rust_result(%{"option" => _}, _info) do
    "snakebridge_guest::linked::write_option(out)"
  end

  defp encode_rust_result(_, _info) do
    "out.write()"
  end
end
