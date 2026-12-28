defmodule SnakeBridge.Compiler.Pixels do
  @moduledoc "Single-call raster projections anchored to an observed decoder."
  @limits %{
    formats: [:bmp24, :png8_rgb, :png8_rgba],
    frames: 1,
    axis: 4096,
    pixels: 4_194_304,
    surface_bytes: 16_777_216,
    encoded_bytes: 1_048_576,
    coordinates: :top_left,
    metadata: :none,
    orientation: :stored
  }
  @rectangle (for key <- ~w(x y width height) do
                %{
                  name: key,
                  type: "i64",
                  required: true,
                  nullable: false,
                  min: if(key in ["x", "y"], do: 0, else: 1),
                  max: @limits.axis
                }
              end)

  def project(%{projection: %{ir: ir} = p} = row, inventory, spec) when is_map(spec) do
    steps = evidence(ir.lowering.adapter, inventory, spec)
    lowering = Map.merge(ir.lowering, %{members: spec, steps: steps})
    ir = %{ir | lowering: lowering}

    evidence =
      if ir.language == :python, do: Map.put(p.evidence, "members", spec), else: p.evidence

    p = %{p | ir: ir, evidence: evidence}
    row = %{row | projection: p, provenance: [row.provenance | steps]}
    if ir.lowering.adapter == :dimensions, do: operations(row, p, ir), else: [row]
  end

  def project(row, _, _), do: [row]

  defp operations(row, p, ir) do
    [
      row
      | for {action, output, params} <- [
              {:inspect_image, "json", []},
              {:crop_image, "bytes", @rectangle}
            ] do
          name = Atom.to_string(action)

          route =
            if is_list(row.route), do: row.route ++ ["#" <> name], else: row.route <> "#" <> name

          semantic =
            Map.merge(ir.semantic, %{
              output: output,
              conversion: action,
              parameters: [SnakeBridge.Compiler.OperationIR.required("data", "raster") | params],
              raster: @limits
            })

          lowering = Map.merge(ir.lowering, %{adapter: action, keywords: []})
          contract = %{ir | semantic: semantic, lowering: lowering, projection: name}

          %{
            row
            | route: route,
              selection: %{name: name},
              projection:
                SnakeBridge.Compiler.OperationIR.linked_projection(
                  contract,
                  name,
                  p.source,
                  p.evidence,
                  p.doc
                )
          }
        end
    ]
  end

  defp identifiers!(spec, roles) do
    unless Enum.sort(Map.keys(spec)) == Enum.sort(roles) and
             Enum.all?(
               Map.values(spec),
               &(is_binary(&1) and Regex.match?(~r/\A[A-Za-z][A-Za-z0-9_]{0,63}\z/, &1))
             ),
           do: raise(ArgumentError, "expected public identifiers for #{inspect(roles)}")
  end

  defp evidence(:dimensions, %{"root" => lib, "symbols" => symbols}, s) do
    identifiers!(s, ~w(receiver formats size mode decode crop encode close metadata encoding))

    for {role, arity} <- [
          {"size", nil},
          {"mode", nil},
          {"decode", 0},
          {"crop", 1},
          {"encode", 1},
          {"close", 0}
        ] do
      name = s[role]

      case Enum.filter(symbols, &(&1["identity"] == [lib, s["receiver"], name])) do
        [%{"kind" => "attr"} = item] when is_nil(arity) ->
          item

        [
          %{"kind" => "method", "activity" => "sync", "signatures" => [%{"parameters" => params}]} =
              item
        ] ->
          {pos, rest} = Enum.split(params, arity)

          unless length(pos) == arity and
                   Enum.all?(pos, &(&1["kind"] in ["positional_only", "positional_or_keyword"])) and
                   Enum.all?(rest, fn p ->
                     p["kind"] == "var_keyword" or
                       p["default"]["status"] in ["present_unknown", "literal"]
                   end) and
                   (role != "encode" or
                      Enum.any?(
                        rest,
                        &(&1["name"] == s["encoding"] and
                            &1["kind"] in ["positional_or_keyword", "keyword_only"])
                      )),
                 do: raise(ArgumentError, "changed #{role} method #{name}")

          item

        _ ->
          raise ArgumentError, "unverified #{role} member #{name}"
      end
    end
  end

  defp evidence(:mime_type, %{"items" => items}, s) do
    identifiers!(s, ~w(format mime))
    [method!(items, s["format"], s["mime"], ["self"])]
  end

  defp evidence(:dimensions, %{"items" => items, "resolution" => %{"features" => active}}, spec) do
    {needed, s} = Map.pop(spec, "features", [])

    unless is_list(needed) and needed -- active == [],
      do: raise(ArgumentError, "missing required decoder features")

    identifiers!(
      s,
      ~w(reader create format bmp png limits apply axis_x axis_y allocation decode surface width height color mode rgb rgba crop encode)
    )

    for {owner, role, args} <- [
          {"reader", "create", [%{"binder" => "owner", "index" => 0}, s["format"]]},
          {"reader", "apply", ["self", s["limits"]]},
          {"reader", "decode", ["self"]},
          {"surface", "width", ["self"]},
          {"surface", "height", ["self"]},
          {"surface", "color", ["self"]},
          {"surface", "crop", ~w(self u32 u32 u32 u32)},
          {"surface", "encode", ["self", %{"binder" => "method", "index" => 0}, s["format"]]}
        ],
        do: method!(items, s[owner], s[role], args)
  end

  defp method!(items, owner, name, args) do
    case Enum.filter(items, &(&1["owner_name"] == owner and &1["name"] == name)) do
      [%{"restricted" => false, "conditions" => [], "args" => ^args} = item] -> item
      _ -> raise ArgumentError, "unverified method #{owner}::#{name}"
    end
  end
end
