defmodule SnakeBridge.Compiler.Static do
  @moduledoc "Deterministic compiler for reviewed linked exports."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Observation, OperationIR}

  @types %{
    "boolean" => "boolean()",
    "json" => "term()",
    "i64" => "integer()",
    "float" => "float()",
    "bytes" => "Snakepit.Core.Value.Bytes.t()",
    "string" => "String.t()",
    "list" => "[integer()]",
    "handle" => "Snakepit.Core.Handle.t()"
  }

  def python(module, rows, evidence), do: selected(module, "python", rows, evidence, %{})

  defp selected(module, language, rows, evidence, native) do
    with true <-
           Compiler.module?(module) and
             hd(String.split(module, ".")) not in ["Elixir", "Snakepit", "SnakeBridge"],
         true <- is_map(evidence) and Observation.bounded_list?(rows, 4096) and rows != [],
         {:ok, plan} <-
           Observation.collect(Enum.sort(rows), &project(&1, language, evidence, native)),
         :ok <- Compiler.validate_selection(plan) do
      {artifact, exports} = emit(module, language, plan)
      {artifact.source, exports}
    else
      false -> {:error, :invalid_static_selection}
      error -> error
    end
  end

  defp project([name, library, symbol, input, output], language, evidence, native) do
    {observed, digest} = source(language, name, library, symbol, evidence)

    with :ok <- validate_export(name, library, symbol, input, output) do
      cond do
        language == "python" and not python_evidence?(observed, library, symbol, input, output) ->
          {:error, {:invalid_static_evidence, name}}

        language == "python" and observed["signature"] == "unavailable" and
            not observed["accepted"] ->
          {:error, {:unreviewed_signature, name}}

        not (is_binary(digest) and Regex.match?(~r/\A[0-9a-f]{64}\z/, digest)) ->
          {:error, {:invalid_source_digest, name}}

        true ->
          project_ir(language, name, library, symbol, input, output, native, digest)
      end
    end
  end

  defp project(_, _, _, _), do: {:error, :invalid_export}

  defp project_ir(language, name, library, symbol, input, output, native, digest) do
    raw = native[library <> "::" <> symbol]

    errors =
      cond do
        language == "python" -> :python_exception
        fallible?(raw["result"]) -> :foreign_error
        true -> :infallible
      end

    lang = if language == "rust", do: :rust, else: :python

    ir =
      OperationIR.linked(
        lang,
        library,
        symbol,
        :direct,
        [OperationIR.required("value", input)],
        output,
        errors,
        %{args: raw["args"], result: raw["result"], keywords: []}
      )

    {:ok, %{name: name, arity: 1 + length(OperationIR.fixed(ir)), ir: ir, source: digest}}
  end

  defp source(language, name, library, symbol, evidence) do
    key =
      if language == "rust" and is_binary(library) and is_binary(symbol),
        do: library <> "::" <> symbol,
        else: name

    observed = evidence[key]

    digest =
      if(language == "rust",
        do: observed,
        else: if(is_map(observed), do: observed["source_sha256"])
      )

    {observed, digest}
  end

  defp validate_export(name, library, symbol, input, output) do
    plain = ~r/\A[a-z][a-z0-9_]*\z/

    cond do
      not Compiler.name?(name) ->
        {:error, :invalid_export_name}

      not (is_binary(library) and byte_size(library) <= 256 and Regex.match?(plain, library) and
             is_binary(symbol) and byte_size(symbol) <= 256 and Regex.match?(plain, symbol)) ->
        {:error, {:invalid_symbol, name}}

      not (Map.has_key?(@types, input) and Map.has_key?(@types, output)) ->
        {:error, {:unsupported_type, name}}

      input == "handle" and output == "handle" ->
        {:error, {:unsupported_resource_policy, name}}

      true ->
        :ok
    end
  end

  defp python_evidence?(evidence, library, symbol, input, output) when is_map(evidence) do
    Enum.sort(Map.keys(evidence)) == ~w(accepted callable declared signature source_sha256) and
      evidence["callable"] == %{"module" => library, "path" => String.split(symbol, ".")} and
      evidence["declared"] == %{"input" => input, "output" => output} and
      evidence["signature"] in ["observed", "unavailable"] and is_boolean(evidence["accepted"]) and
      (evidence["signature"] != "observed" or evidence["accepted"])
  end

  defp python_evidence?(_, _, _, _, _), do: false

  defp emit(module, language, plan) do
    entries =
      for %{name: name, ir: ir, source: digest} = projection <- plan do
        identity = OperationIR.identity(ir)

        %{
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
        |> Map.merge(Map.get(projection, :evidence, %{}))
      end

    exports = Compiler.Identity.ordered_json(entries)

    render = fn %{entry: e, doc: doc, arities: arities} ->
      result = if e["output"] == "handle", do: :handle, else: :copy
      {fixed, optional} = Enum.split_with(e["parameters"], & &1.required)
      names = Enum.map(optional, & &1.name)
      args = Enum.with_index(fixed, fn rule, i -> {rule.name, "arg#{i}"} end)

      slots =
        "%{" <>
          Enum.map_join(args, ", ", fn {key, v} ->
            inspect(key) <> " => " <> v
          end) <> "}"

      required = Enum.map_join(args, "", fn {_, v} -> ", " <> v end)
      required_types = Enum.map_join(fixed, "", &(", " <> input_type(&1.type)))

      Enum.map_join(arities, "\n", fn arity ->
        {params, types, options} =
          if arity > 1 + length(args),
            do: {", options", ", map() | list()", ", options, #{inspect(names)}"},
            else: {"", "", ""}

        Compiler.wrapper(
          e["name"],
          "ctx" <> required <> params,
          required_types <> types,
          Map.fetch!(@types, e["output"]),
          String.trim(
            "Call #{e["library"]}.#{e["symbol"]}.\n\n" <>
              projection_doc(get_in(fixed, [Access.at(0), :type]), doc)
          ),
          "SnakeBridge.Runtime.call(ctx, #{inspect(e["ref"])}, #{slots}, #{inspect(result)}#{options})"
        )
      end)
    end

    rows =
      Enum.zip_with(entries, plan, fn entry, p ->
        %{
          name: entry["name"],
          arities: Compiler.arities(p),
          entry: entry,
          doc: Map.get(p, :doc, "")
        }
      end)

    header = "def digest(), do: " <> inspect(hash(exports))
    artifact = Compiler.artifact(module, rows, header, render)
    {%{artifact | source: IO.iodata_to_binary(Code.format_string!(artifact.source))}, exports}
  end

  defp projection_doc("reader", _),
    do: "Read compressed bytes in memory. Output beyond 262,144 bytes returns a completed error."

  defp projection_doc("raster", _),
    do:
      "Inspect or crop a static RGB/RGBA PNG or 24-bit BMP. Coordinates are x, y, width, height in source pixels from the top left."

  defp projection_doc("bmp", _),
    do:
      "Return [width, height] for a complete 24-bit uncompressed BMP with a 54-byte header and dimensions up to 4096."

  defp projection_doc(_, doc), do: doc

  defp input_type(type) when type in ["reader", "bmp", "json_bytes", "raster"],
    do: @types["bytes"]

  defp input_type(type), do: Map.fetch!(@types, type)

  defp hash(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  @rust %{
    "i64" => "i64",
    "bool" => "boolean",
    "f64" => "float",
    "String" => "string",
    "Vec<u8>" => "bytes",
    "Vec<i64>" => "list",
    "Result<i64,String>" => "i64",
    "Result<Vec<u8>,String>" => "bytes"
  }

  defp fallible?("Result<" <> _), do: true
  defp fallible?(_), do: false

  def rust(module, functions, policies)
      when is_map(functions) and is_map(policies) and map_size(functions) in 1..4096 do
    with true <- Enum.all?(Map.keys(policies), &Map.has_key?(functions, &1)),
         {:ok, rows} <- Observation.collect(Enum.sort(functions), &rust_row(&1, policies)),
         evidence =
           Map.new(functions, fn {path, f} ->
             {path, f["source_sha256"]}
           end),
         {source, exports} when is_binary(source) <-
           selected(module, "rust", rows, evidence, functions) do
      {source, exports,
       dispatch(exports, fn e -> Map.fetch!(functions, e["library"] <> "::" <> e["symbol"]) end)}
    else
      false -> {:error, :unknown_resource_policy}
      error -> error
    end
  end

  def rust(_, _, _), do: {:error, :invalid_rust_input}

  defp rust_row(
         {path, %{"args" => [arg], "result" => result, "hidden" => false, "deprecated" => false}},
         policies
       )
       when is_binary(path) do
    policy = Map.get(policies, path, :copy)

    with [lib, symbol] <- String.split(path, "::"),
         true <-
           not fallible?(arg) and Map.has_key?(@rust, arg) and
             Map.has_key?(@rust, result),
         true <-
           policy == :copy or (policy == :retain and result == "Vec<u8>") or
             (policy == :borrow and arg == "Vec<u8>") do
      {:ok,
       [
         symbol,
         lib,
         symbol,
         if(policy == :borrow, do: "handle", else: @rust[arg]),
         if(policy == :retain, do: "handle", else: @rust[result])
       ]}
    else
      _ -> {:error, {:invalid_rust_binding, path}}
    end
  end

  defp rust_row(_, _), do: {:error, :unsupported_signature}

  @doc false
  def owned_types(args, out) do
    if length(args) <= 64 and Enum.all?(args, &(not fallible?(&1) and Map.has_key?(@rust, &1))) and
         Map.has_key?(@rust, out),
       do: {Enum.map(args, &Map.fetch!(@rust, &1)), @rust[out]}
  end

  @doc false
  def emit_plan(module, rows, evidence_id) do
    rows = Enum.sort_by(rows, & &1.name)
    language = to_string(hd(rows).ir.language)
    {artifact, exports} = emit(module, language, rows)
    entries = JSON.decode!(exports)

    native =
      if language == "rust" do
        functions =
          Map.new(rows, fn %{ir: ir} ->
            {OperationIR.identity(ir).binding_id,
             %{
               "args" => ir.lowering.args,
               "result" => ir.lowering.result,
               "limit" => ir.semantic[:output_limit],
               "adapter" => ir.lowering.adapter
             }}
          end)

        [
          %{
            path: module <> "/main.rs",
            source: dispatch(exports, fn e -> Map.fetch!(functions, e["binding_id"]) end)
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

  @external_resource Path.expand("../../../priv/raster.rs", __DIR__)
  @raster File.read!(@external_resource)

  @foreign ".map_err(|e|snakepit_guest::HandlerError::Foreign(e.to_string()))?"
  defp call(_, %{"adapter" => :inspect_image}, _),
    do: "raster::process(&Vec::<u8>::read(v,b)?, None)"

  defp call(_, %{"adapter" => :crop_image}, _) do
    fields = Enum.map_join(1..4, ",", fn i -> "i64::read(args[#{i}],b)?" end)
    "raster::process(&Vec::<u8>::read(v,b)?, Some([#{fields}]))"
  end

  defp call(path, %{"adapter" => :reader, "args" => args, "limit" => limit}, _) do
    level = if length(args) == 2, do: ", Default::default()", else: ""

    """
    {
      let data = Vec::<u8>::read(v,b)?;
      let reader = #{path}(data.as_slice()#{level});
      let mut out = Vec::new();
      std::io::Read::read_to_end(&mut std::io::Read::take(reader,#{limit + 1}),&mut out)#{@foreign};
      if out.len()>#{limit} {return Err(snakepit_guest::HandlerError::Foreign("reader output limit".into()));}
      out.write()
    }
    """
  end

  defp call(path, %{"adapter" => :serialize_json}, _) do
    [crate | _] = String.split(path, "::")

    """
    {
       let value = #{crate}::Value::read(v,b)?;
       let encoded = #{path}(&value)#{@foreign};
       if encoded.len()>1_048_576 {return Err(snakepit_guest::HandlerError::Foreign("JSON result limit".into()));}
       encoded.write()
    }
    """
  end

  defp call(path, %{"adapter" => adapter}, input)
       when adapter in [:deserialize_json, :parse_json] do
    write =
      if adapter == :parse_json,
        do: "parsed.write()",
        else: "snakebridge_guest::linked::normalized_json(parsed)"

    [crate | _] = String.split(path, "::")

    {read, arg} =
      if input == "string",
        do: {"String::read(v,b)?.into_bytes()", "std::str::from_utf8(&data)#{@foreign}"},
        else: {"Vec::<u8>::read(v,b)?", "&data"}

    """
    {
      let mut data = #{read};
      snakebridge_guest::linked::signed_json(&mut data)?;
      let parsed = #{path}::<#{crate}::Value>(#{arg})#{@foreign};
      #{write}
    }
    """
  end

  defp call(path, %{"adapter" => :dimensions}, _) do
    [crate | _] = String.split(path, "::")

    """
    {
      let data = Vec::<u8>::read(v,b)?;
      let reader = #{crate}::ImageReader::with_format(std::io::Cursor::new(data),#{crate}::ImageFormat::Bmp);
      let (width,height) = #{path}(reader)#{@foreign};
      vec![i64::from(width),i64::from(height)].write()
    }
    """
  end

  defp call(path, %{"adapter" => :mime_type}, _) do
    "#{path}(&Vec::<u8>::read(v,b)?)#{@foreign}.to_mime_type().to_owned().write()"
  end

  defp call(path, %{"args" => inputs, "result" => out}, _) do
    arguments =
      Enum.map_join(Enum.with_index(inputs), ",", fn {type, i} ->
        "<#{type}>::read(args[#{i}],b)?"
      end)

    suffix = if fallible?(out), do: ".map_err(snakepit_guest::HandlerError::Foreign)?", else: ""
    "#{path}(#{arguments})#{suffix}.write()"
  end

  defp dispatch(exports, lookup) do
    entries = JSON.decode!(exports)

    raster =
      case Enum.uniq(
             for %{"parameters" => [%{"type" => "raster"} | _], "library" => lib} <- entries,
                 do: lib
           ) do
        [] -> ""
        [lib] -> String.replace(@raster, "__CRATE__", lib)
      end

    arms =
      for e <- entries do
        slots = JSON.encode!(Enum.map(e["parameters"], & &1["name"]))
        input = get_in(e, ["parameters", Access.at(0), "type"])
        target = lookup.(e)
        init = if target["adapter"] in [nil, :direct], do: "", else: "let v=args[0];"
        params = if e["parameters"] == [], do: "_,_", else: "args,b"
        path = e["library"] <> "::" <> e["symbol"]

        """
        Export{retain: #{e["output"] == "handle"},borrow: #{input == "handle"},name: "#{e["name"]}",operation:"#{e["ref"]["operation_id"]}",interface:"#{e["ref"]["interface_id"]}",
          slots: &#{slots}, call: |#{params}| {#{init} #{call(path, target, input)}}},
        """
      end

    """
    use snakebridge_guest::linked::{Export,Table,CopyValue};
    #{raster}
    static EXPORTS:&[Export]=&[#{arms}];
    fn main()->Result<(), &'static str>{snakepit_guest::serve("#{hash(exports)}",&std::env::args().nth(1).ok_or("deployment")?,Table::new(EXPORTS)?)}
    """
  end
end
