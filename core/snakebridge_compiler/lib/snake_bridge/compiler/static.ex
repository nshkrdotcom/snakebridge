defmodule SnakeBridge.Compiler.Static do
  @moduledoc "General deterministic compiler for reviewed linked exports (Phase 3)."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{RustType, SemanticIR}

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
    "json" => "term()",
    "dynamic" => "term()"
  }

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

  @doc "Resolve a Rust input type (AST or string) to a closed wire type via RustType."
  def rust_input_type(type, resources \\ %{}) do
    case RustType.lower_input(type, resources) do
      {:ok, wire, _codec, nil} -> {:ok, wire}
      {:ok, wire, _codec, mode} -> {:ok, wire, mode}
      :error -> :error
    end
  end

  @doc "Resolve a Rust output type (AST or string) to `{:ok, wire_type, info}` via RustType."
  def rust_output_type(type, resources \\ %{}) do
    case RustType.lower_output(type, resources) do
      {:ok, wire, _codec, info} -> {:ok, wire, info}
      :error -> :error
    end
  end

  @doc false
  def direct_types(args, out, resources \\ %{}) do
    with {:ok, output, result_codec, out_info} <- RustType.lower_output(out, resources),
         true <- length(args) <= 64,
         lowered = Enum.map(args, &RustType.lower_input(&1, resources)),
         true <- Enum.all?(lowered, &match?({:ok, _, _, _}, &1)) do
      inputs = Enum.map(lowered, fn {:ok, wire, _codec, mode} -> {wire, mode} end)
      arg_codecs = Enum.map(lowered, fn {:ok, _wire, codec, _mode} -> codec end)

      out_info =
        out_info
        |> Map.put(:arg_codecs, arg_codecs)
        |> Map.put(:result_codec, result_codec)

      {:ok, inputs, output, out_info}
    else
      _ -> nil
    end
  end

  defp emit(module, language, plan) do
    entries =
      for %{name: name, ir: ir, source: digest} = projection <- plan do
        identity = SemanticIR.identity(ir)

        base = %{
          "name" => name,
          "source_sha256" => digest,
          "library" => ir.origin.family,
          "symbol" => ir.item,
          "parameters" => Enum.map(ir.semantic.parameters, &Map.drop(&1, [:default])),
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

    render = fn %{entry: e, doc: doc, arity: base, ir: ir} = projection ->
      result = if returns_handle?(e["output"]), do: :handle, else: :copy
      {fixed, optional} = Enum.split_with(e["parameters"], & &1.required)
      opt_pos_names = get_in(ir.lowering.monomorphization || %{}, [:optional_positionals]) || []
      opt_pos_set = MapSet.new(opt_pos_names)
      opt_pos = Enum.filter(optional, &MapSet.member?(opt_pos_set, &1.name))
      opt_kw = Enum.reject(optional, &MapSet.member?(opt_pos_set, &1.name))
      has_kw = opt_kw != []
      all_opt_names = Enum.map(optional, & &1.name)
      doc_str = String.trim("Call #{e["library"]}.#{e["symbol"]}.\n\n" <> doc)

      fixed_pairs = Enum.with_index(fixed, fn rule, i -> {rule.name, "arg#{i}"} end)
      fixed_params = Enum.map_join(fixed_pairs, "", fn {_, v} -> ", " <> v end)
      fixed_types = Enum.map_join(fixed, "", &(", " <> typespec(&1.type)))

      slots_expr = fn pairs ->
        "%{" <> Enum.map_join(pairs, ", ", fn {k, v} -> inspect(k) <> " => " <> v end) <> "}"
      end

      Enum.map_join(Compiler.arities(projection), "\n", fn arity ->
        k = arity - base

        cond do
          opt_pos == [] ->
            {params, types, options} =
              if k > 0,
                do: {", options", ", map() | list()", ", options, #{inspect(all_opt_names)}"},
                else: {"", "", ""}

            Compiler.wrapper(
              e["name"],
              "ctx" <> fixed_params <> params,
              fixed_types <> types,
              typespec(e["output"]),
              doc_str,
              "SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots_expr.(fixed_pairs)}, #{inspect(result)}#{options})"
            )

          k == 0 ->
            Compiler.wrapper(
              e["name"],
              "ctx" <> fixed_params,
              fixed_types,
              typespec(e["output"]),
              doc_str,
              "SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots_expr.(fixed_pairs)}, #{inspect(result)})"
            )

          not has_kw ->
            taken = Enum.take(opt_pos, k)
            pos_pairs = Enum.with_index(taken, fn r, i -> {r.name, "opt#{i}"} end)
            pos_params = Enum.map_join(pos_pairs, "", fn {_, v} -> ", " <> v end)
            pos_types = Enum.map_join(taken, "", &(", " <> opt_typespec(&1)))

            Compiler.wrapper(
              e["name"],
              "ctx" <> fixed_params <> pos_params,
              fixed_types <> pos_types,
              typespec(e["output"]),
              doc_str,
              "SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots_expr.(fixed_pairs ++ pos_pairs)}, #{inspect(result)})"
            )

          k > length(opt_pos) ->
            pos_pairs = Enum.with_index(opt_pos, fn r, i -> {r.name, "opt#{i}"} end)
            pos_params = Enum.map_join(pos_pairs, "", fn {_, v} -> ", " <> v end)
            pos_types = Enum.map_join(opt_pos, "", &(", " <> opt_typespec(&1)))
            kw_names = Enum.map(opt_kw, & &1.name)

            Compiler.wrapper(
              e["name"],
              "ctx" <> fixed_params <> pos_params <> ", options",
              fixed_types <> pos_types <> ", map() | list()",
              typespec(e["output"]),
              doc_str,
              "SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots_expr.(fixed_pairs ++ pos_pairs)}, #{inspect(result)}, options, #{inspect(kw_names)})"
            )

          true ->
            # Intermediate arity with both optional positionals and keyword options:
            # Clause 1 handles (k-1 positionals + options map/list); Clause 2 handles k positionals.
            taken_k = Enum.take(opt_pos, k)
            taken_prev = Enum.take(opt_pos, k - 1)
            last_rule = List.last(taken_k)
            prev_pairs = Enum.with_index(taken_prev, fn r, i -> {r.name, "opt#{i}"} end)
            prev_params = Enum.map_join(prev_pairs, "", fn {_, v} -> ", " <> v end)
            prev_types = Enum.map_join(taken_prev, "", &(", " <> opt_typespec(&1)))
            k_pairs = prev_pairs ++ [{last_rule.name, "opt#{k - 1}"}]
            rem_kw = Enum.map(Enum.drop(opt_pos, k - 1) ++ opt_kw, & &1.name)
            {pattern, guard, option_type} = options_clause(last_rule.type)
            raw = Compiler.outcome_name(e["name"])

            spec_types =
              "SnakeBridge.Context.t()" <>
                fixed_types <> prev_types <> ", #{opt_typespec(last_rule)} | #{option_type}"

            """
              @doc #{inspect(doc_str, printable_limit: :infinity)}
              @spec #{e["name"]}(#{spec_types}) :: SnakeBridge.Result.t(#{typespec(e["output"])})
              def #{e["name"]}(ctx#{fixed_params}#{prev_params}, arg), do: SnakeBridge.Result.project(#{raw}(ctx#{fixed_params}#{prev_params}, arg))

              @doc "Attempt the operation once and return its full settlement."
              @spec #{raw}(#{spec_types}) :: Snakepit.Core.Outcome.t()
              def #{raw}(ctx#{fixed_params}#{prev_params}, #{pattern}) when #{guard}, do: SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots_expr.(fixed_pairs ++ prev_pairs)}, #{inspect(result)}, options, #{inspect(rem_kw)})
              def #{raw}(ctx#{fixed_params}#{prev_params}, opt#{k - 1}), do: SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots_expr.(fixed_pairs ++ k_pairs)}, #{inspect(result)})
            """
        end
      end)
    end

    rows = Enum.zip_with(plan, entries, &Map.put(&1, :entry, &2))

    header = "def digest(), do: " <> inspect(hash(exports))
    artifact = Compiler.artifact(module, rows, header, render)
    {%{artifact | source: IO.iodata_to_binary(Code.format_string!(artifact.source))}, exports}
  end

  defp hash(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  defp opt_typespec(%{nullable: true, type: t}), do: "#{typespec(t)} | nil"
  defp opt_typespec(%{type: t}), do: typespec(t)

  # At an overlapping arity never interpret valid positional data as options.
  defp options_clause(%{"option" => inner}), do: options_clause(inner)

  defp options_clause(type) when type in ["dynamic", "json"],
    do:
      {"{:options, options}", "is_map(options) or is_list(options)", "{:options, map() | list()}"}

  defp options_clause(type)
       when is_map_key(type, "map") or is_map_key(type, "record") or is_map_key(type, "variant"),
       do: {"options", "is_list(options)", "list()"}

  defp options_clause(type) when is_map_key(type, "list") or is_map_key(type, "tuple"),
    do: {"options", "is_map(options) and not is_struct(options)", "map()"}

  defp options_clause(_),
    do:
      {"options", "(is_map(options) and not is_struct(options)) or is_list(options)",
       "map() | list()"}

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
            retains: #{returns_handle?(e["output"])},
            name: "#{e["name"]}",
            operation: "#{e["ref"]["operation_id"]}",
            interface: "#{e["ref"]["interface_hash"]}",
            slots: &#{slots},
            call: |ctx, args, b| { #{body} },
        },
        """
      end

    """
    #![allow(deprecated, irrefutable_let_patterns, unused_variables, dead_code)]
    use snakebridge_guest::linked::{CopyValue, Export, Resource, Table};
    #{resource_enum}
    static EXPORTS: &[Export<ResourceSlot>] = &[
    #{Enum.join(arms, "\n")}
    ];
    fn run() -> Result<(), &'static str> {
        let args: Vec<_> = std::env::args_os().collect();
        if args.len() != 4 { return Err("installation arguments"); }
        let (descriptor, transport) = snakebridge_guest::launch::configuration(
            std::path::Path::new(&args[1]), args[2].to_str().ok_or("deployment")?,
            std::path::Path::new(&args[3]), "#{hash(exports)}")?;
        let result = snakepit_guest::serve(descriptor, transport,
            |context| Table::new(EXPORTS, context).map_err(Into::into));
        match (result.reason, result.cleanup) {
            (snakepit_guest::TerminationReason::Closed, snakepit_guest::CleanupResult::Complete) => Ok(()),
            _ => Err("session ended without complete closure"),
        }
    }
    fn main() {
        if let Err(reason) = run() { eprintln!("snakebridge: {}", reason); std::process::exit(1); }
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

    arg_codecs = Map.get(out_info, :arg_codecs) || []

    {decls, exprs} =
      params
      |> Enum.with_index()
      |> Enum.map(fn {param, idx} ->
        rust_ty = Enum.at(rust_args, idx)
        codec = Enum.at(arg_codecs, idx)

        case {param["type"], out_info[:configure]} do
          {%{"record" => fields}, method} when is_binary(method) ->
            decode_record(fields, rust_ty, idx)

          _ ->
            decode_rust_arg(param, rust_ty, codec, idx)
        end
      end)
      |> Enum.unzip()

    indexed = Enum.with_index(params)

    checks =
      for {%{"type" => %{"handle" => kind}} = p, i} <- indexed do
        "(args[#{i}], #{inspect(kind)}, #{p["mode"] in ["consume", "borrow_mut"]})"
      end

    preflight = if checks == [], do: [], else: ["ctx.check_args(&[#{Enum.join(checks, ", ")}])?;"]

    ordered =
      Enum.zip(indexed, decls)
      |> Enum.sort_by(fn {{p, _}, _} ->
        cond do
          not is_map(p["type"]) or not Map.has_key?(p["type"], "handle") -> 0
          p["mode"] == "consume" -> 1
          true -> 2
        end
      end)

    copied =
      Enum.flat_map(ordered, fn
        {_, {:construct, validation, _}} -> [validation]
        {{%{"type" => %{"handle" => _}}, _}, _} -> []
        {_, declaration} -> [declaration]
      end)

    ownership =
      Enum.flat_map(ordered, fn
        {_, {:construct, _, construction}} -> [construction]
        {{%{"type" => %{"handle" => _}}, _}, declaration} -> [declaration]
        _ -> []
      end)

    # This marker precedes native defaults/takes/borrows. Putting it after a
    # borrowed reference would require another mutable borrow of the table.
    decls = preflight ++ copied ++ ["ctx.enter_foreign();"] ++ ownership

    {decls, exprs} =
      if out_info[:writer],
        do:
          {decls ++
             [
               "let mut sink = snakebridge_guest::linked::BoundedWriter::new(output_budget.remaining_bytes());"
             ], List.insert_at(exprs, 1, "&mut sink")},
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
        "let out = #{invoke_expr}.map_err(|e| { use snakebridge_guest::linked::*; snakepit_guest::HandlerError::Foreign((&&ErrorFmt(&e)).format_err()) })?;"
      else
        "let out = #{invoke_expr};"
      end

    encode_stmt =
      cond do
        limit = out_info[:read_limit] ->
          "snakebridge_guest::linked::bounded_read(out, #{limit}, output_budget)"

        out_info[:writer] ->
          "let () = out; sink.into_inner().write(output_budget)"

        true ->
          encode_rust_result(entry["output"], out_info)
      end

    budgets = [
      "let mut input_state = ctx.conversion_budget(); let input_budget = &mut input_state;",
      "let mut output_state = ctx.conversion_budget(); let output_budget = &mut output_state;",
      "input_budget.arguments(&[#{Enum.map_join(params, ", ", &inspect(&1["name"]))}])?;"
    ]

    Enum.join(budgets ++ decls ++ [call_stmt, encode_stmt], "\n")
  end

  defp decode_record(fields, path, i) do
    values =
      Enum.with_index(fields, fn %{"name" => key, "type" => %{"positive" => type, "max" => cap}},
                                 index ->
        {key, "v#{i}_#{index}",
         "let v#{i}_#{index} = #{type}::read(fields.remove(\"#{key}\").ok_or(\"missing field\")?, b, input_budget)?; if v#{i}_#{index} == 0 || v#{i}_#{index} > #{cap} { return Err(\"limit outside policy\"); }"}
      end)

    names =
      Enum.map_join(values, ", ", &elem(&1, 1)) <> if(length(values) == 1, do: ",", else: "")

    validation =
      "let mut fields = snakebridge_guest::linked::read_record_map(args[#{i}], input_budget)?; let (#{names}) = snakebridge_guest::linked::read_tuple(input_budget, |input_budget| { #{Enum.map_join(values, " ", &elem(&1, 2))} if !fields.is_empty() { return Err(\"unknown field\"); } Ok((#{names})) })?;"

    assigns =
      Enum.map_join(values, " ", fn {key, value, _} -> "a#{i}.#{key} = Some(#{value});" end)

    {{:construct, validation, "let mut a#{i} = #{path}::default(); #{assigns}"}, "a#{i}"}
  end

  defp decode_rust_arg(%{"type" => %{"enum" => %{"values" => values}}}, path, _codec, i) do
    arms = Enum.map_join(values, " ", fn variant -> "\"#{variant}\" => #{path}::#{variant}," end)

    {"let a#{i} = match snakebridge_guest::linked::text(args[#{i}], input_budget)? { #{arms} _ => return Err(\"invalid enum\".into()) };",
     "a#{i}"}
  end

  defp decode_rust_arg(%{"type" => %{"json_document" => repr}}, rust_ty, codec, idx) do
    {decl, arg} = decode_rust_arg(%{"type" => repr}, rust_ty, codec, idx)
    bytes = if repr == "string", do: "#{arg}.as_bytes()", else: arg

    checked =
      if repr == "string",
        do: "std::str::from_utf8(&doc#{idx}).map_err(|_| \"utf8\")?",
        else: "&doc#{idx}"

    {"#{decl} let mut doc#{idx} = #{bytes}.to_vec(); snakebridge_guest::linked::signed_json(&mut doc#{idx})?;",
     checked}
  end

  defp decode_rust_arg(%{"type" => %{"handle" => kind}} = param, rust_ty, codec, idx) do
    resolved =
      case codec do
        {:handle, ^kind, _, _} = c ->
          c

        _ ->
          mode =
            case Map.get(param, "mode", "borrow") do
              "borrow_mut" -> :borrow_mut
              "consume" -> :consume
              _ -> :borrow
            end

          {:handle, kind, mode, kind == "buffer" and rust_ty == "&[u8]"}
      end

    RustType.emit_decode(resolved, idx)
  end

  defp decode_rust_arg(_param, rust_ty, nil, idx) do
    {:ok, _wire, codec, _mode} = RustType.lower_input(rust_ty, %{})
    RustType.emit_decode(codec, idx)
  end

  defp decode_rust_arg(_param, _rust_ty, codec, idx) do
    RustType.emit_decode(codec, idx)
  end

  defp encode_rust_result(_output, %{result_codec: codec}) when not is_nil(codec) do
    RustType.emit_encode(codec, "out")
  end

  defp encode_rust_result(%{"handle" => kind}, _info) do
    RustType.emit_encode({:retain, kind}, "out")
  end

  defp encode_rust_result(%{"option" => %{"handle" => kind}}, _info) do
    RustType.emit_encode({:retain_option, kind}, "out")
  end

  defp encode_rust_result("string", %{static_str: true}) do
    RustType.emit_encode(:static_str, "out")
  end

  defp encode_rust_result(_, _info) do
    RustType.emit_encode(:copy, "out")
  end
end
