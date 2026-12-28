defmodule SnakeBridge.Compiler.Static do
  @moduledoc "Deterministic compiler for reviewed linked exports."
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.OperationIR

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

    render = fn %{entry: e, doc: doc, arity: base} = projection ->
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

      Enum.map_join(Compiler.arities(projection), "\n", fn arity ->
        {params, types, options} =
          if arity > base,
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

    rows = Enum.zip_with(plan, entries, &Map.put(&1, :entry, &2))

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

  @owned %{
    "i64" => "i64",
    "bool" => "boolean",
    "f64" => "float",
    "String" => "string",
    "Vec<u8>" => "bytes",
    "Vec<i64>" => "list"
  }
  @inputs Map.merge(@owned, %{"&str" => "string", "&[u8]" => "bytes"})
  @fallible Map.new(@owned, fn {ty, domain} -> {"Result<#{ty},String>", domain} end)

  def fallible?(out), do: Map.has_key?(@fallible, out)

  @doc false
  def direct_types(args, out) do
    output = @owned[out] || @fallible[out]

    if not is_nil(output) and length(args) <= 64 and Enum.all?(args, &Map.has_key?(@inputs, &1)),
      do: {Enum.map(args, &Map.fetch!(@inputs, &1)), output}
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
               "reader_default" => ir.lowering.reader_default,
               "result" => ir.lowering.result,
               "limit" => ir.semantic[:output_limit],
               "members" => ir.lowering[:members],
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

  @foreign ".map_err(|e|snakepit_guest::HandlerError::Foreign(e.to_string()))?"
  defp call(path, %{"adapter" => action, "members" => s}, _)
       when action in [:inspect_image, :crop_image] do
    [lib | _] = String.split(path, "::")

    {rect, emit} =
      if action == :crop_image do
        fields = Enum.map_join(1..4, ",", fn i -> "i64::read(args[#{i}],b)?" end)

        {"let rect = [#{fields}]; let bounds = Some(rect);",
         """
         let [x,y,cw,ch] = rect;
         let crop: #{lib}::#{s["surface"]} = image.#{s["crop"]}(x as u32,y as u32,cw as u32,ch as u32);
         drop(image);
         let mut out = vec![0u8;1_048_576];
         let mut sink = Cursor::new(out.as_mut_slice());
         crop.#{s["encode"]}(&mut sink,#{lib}::#{s["format"]}::#{s["png"]})#{@foreign};
         let written = sink.position() as usize;
         out.truncate(written);
         out.write()
         """}
      else
        {"let bounds = None;",
         """
         mode.describe(w,h).write()
         """}
      end

    """
    use snakebridge_guest::pixels::{checked,Format,Mode};
    use std::io::Cursor;
    let data = snakebridge_guest::linked::byte_slice(v,b)?;
    #{rect}
    let (fmt,w,h,mode) = checked(data,bounds)?;
    let format = match fmt {Format::Bmp=>#{lib}::#{s["format"]}::#{s["bmp"]},Format::Png=>#{lib}::#{s["format"]}::#{s["png"]}};
    let expected = match mode {Mode::Rgb=>#{lib}::#{s["mode"]}::#{s["rgb"]},Mode::Rgba=>#{lib}::#{s["mode"]}::#{s["rgba"]}};
    let mut reader = #{lib}::#{s["reader"]}::#{s["create"]}(Cursor::new(data),format);
    let mut limits = #{lib}::#{s["limits"]}::default();
    limits.#{s["axis_x"]} = Some(w);
    limits.#{s["axis_y"]} = Some(h);
    limits.#{s["allocation"]} = Some(16_777_216);
    reader.#{s["apply"]}(limits);
    let image: #{lib}::#{s["surface"]} = reader.#{s["decode"]}()#{@foreign};
    if image.#{s["width"]}()!=w || image.#{s["height"]}()!=h || image.#{s["color"]}()!=expected {
      return Err(snakepit_guest::HandlerError::Foreign("inconsistent raster".into()));
    }
    #{emit}
    """
  end

  defp call(path, %{"adapter" => :reader, "reader_default" => default, "limit" => limit}, _) do
    level = if default, do: ", <#{default} as std::default::Default>::default()", else: ""

    """
    {
      let data = snakebridge_guest::linked::byte_slice(v,b)?;
      let reader: #{path |> String.split("::") |> Enum.drop(-1) |> Enum.join("::")}<&[u8]> = #{path}(data#{level});
      let mut out = Vec::new();
      std::io::Read::read_to_end(&mut std::io::Read::take(reader,#{limit + 1}),&mut out)#{@foreign};
      if out.len()>#{limit} {return Err(snakepit_guest::HandlerError::Foreign("reader output limit".into()));}
      out.write()
    }
    """
  end

  defp call(path, %{"adapter" => :serialize_json}, _) do
    """
    {
       let value = snakebridge_guest::linked::Json::read(v,b)?;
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

    {read, arg} =
      if input == "string",
        do: {"String::read(v,b)?.into_bytes()", "std::str::from_utf8(&data)#{@foreign}"},
        else: {"Vec::<u8>::read(v,b)?", "&data"}

    """
    {
      let mut data = #{read};
      snakebridge_guest::linked::signed_json(&mut data)?;
      let parsed = #{path}::<snakebridge_guest::linked::Json>(#{arg})#{@foreign};
      #{write}
    }
    """
  end

  defp call(path, %{"adapter" => :dimensions, "members" => s}, _) do
    [crate | _] = String.split(path, "::")

    """
    {
      let data = snakebridge_guest::linked::byte_slice(v,b)?;
      let reader = #{crate}::#{s["reader"]}::#{s["create"]}(std::io::Cursor::new(data),#{crate}::#{s["format"]}::#{s["bmp"]});
      let (width,height) = #{path}(reader)#{@foreign};
      vec![i64::from(width),i64::from(height)].write()
    }
    """
  end

  defp call(path, %{"adapter" => :mime_type, "members" => s}, _) do
    [lib | _] = String.split(path, "::")

    """
    let format: #{lib}::#{s["format"]} = #{path}(snakebridge_guest::linked::byte_slice(v,b)?)#{@foreign};
    let mime: &str = format.#{s["mime"]}();
    mime.to_owned().write()
    """
  end

  defp call(path, %{"args" => inputs, "result" => out}, _) do
    arguments =
      Enum.map_join(Enum.with_index(inputs), ",", fn
        {"&str", i} -> "snakebridge_guest::linked::text(args[#{i}])?"
        {"&[u8]", i} -> "snakebridge_guest::linked::byte_slice(args[#{i}],b)?"
        {type, i} -> "<#{type}>::read(args[#{i}],b)?"
      end)

    suffix = if fallible?(out), do: ".map_err(snakepit_guest::HandlerError::Foreign)?", else: ""

    "let target: fn(#{Enum.join(inputs, ",")}) -> #{out} = #{path}; target(#{arguments})#{suffix}.write()"
  end

  defp dispatch(exports, lookup) do
    entries = JSON.decode!(exports)

    arms =
      for e <- entries do
        slots = JSON.encode!(Enum.map(e["parameters"], & &1["name"]))
        input = get_in(e, ["parameters", Access.at(0), "type"])
        target = lookup.(e)
        init = if target["adapter"] in [nil, :direct], do: "", else: "let v=args[0];"

        params =
          cond do
            e["parameters"] == [] ->
              "_,_"

            target["adapter"] == :direct and Enum.all?(target["args"], &(&1 == "&str")) ->
              "args,_"

            true ->
              "args,b"
          end

        path = e["library"] <> "::" <> e["symbol"]

        """
        Export{retain: #{e["output"] == "handle"},borrow: #{input == "handle"},name: "#{e["name"]}",operation:"#{e["ref"]["operation_id"]}",interface:"#{e["ref"]["interface_id"]}",
          slots: &#{slots}, call: |#{params}| {#{init} #{call(path, target, input)}}},
        """
      end

    """
    use snakebridge_guest::linked::{Export,Table,CopyValue};
    static EXPORTS:&[Export]=&[#{arms}];
    fn main()->Result<(), &'static str>{snakepit_guest::serve("#{hash(exports)}",&std::env::args().nth(1).ok_or("deployment")?,Table::new(EXPORTS)?)}
    """
  end
end
