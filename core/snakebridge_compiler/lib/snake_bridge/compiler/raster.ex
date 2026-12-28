defmodule SnakeBridge.Compiler.Raster do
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

  def expand(%{projection: %{ir: %{lowering: %{adapter: :dimensions}} = ir} = p} = row, inventory) do
    steps = evidence(ir.language, inventory)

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

          lowering = Map.merge(ir.lowering, %{adapter: action, steps: steps, keywords: []})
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
                ),
              provenance: [row.provenance | steps]
          }
        end
    ]
  end

  def expand(row, _), do: [row]

  defp evidence(:python, %{"root" => lib, "symbols" => symbols}) do
    for {name, keys} <- [
          {"size", nil},
          {"mode", nil},
          {"load", []},
          {"close", []},
          {"crop", ["box"]},
          {"save", ~w(fp format params)}
        ] do
      case Enum.filter(symbols, &(&1["identity"] == [lib, "Image", name])) do
        [%{"kind" => "attr"} = item] when is_nil(keys) ->
          item

        [
          %{"kind" => "method", "activity" => "sync", "signatures" => [%{"parameters" => params}]} =
              item
        ] ->
          unless Enum.map(params, & &1["name"]) == keys and
                   Enum.all?(params, &(&1["kind"] in ["positional_or_keyword", "var_keyword"])),
                 do: raise(ArgumentError, "changed image method #{name}")

          item

        _ ->
          raise ArgumentError, "missing or ambiguous image member #{name}"
      end
    end
  end

  defp evidence(:rust, %{"items" => items, "resolution" => %{"features" => features}}) do
    unless ~w(bmp png) -- features == [], do: raise(ArgumentError, "raster requires bmp and png")

    for {owner, name, args, out} <- [
          {"ImageReader", "with_format", [%{"binder" => "owner", "index" => 0}, "ImageFormat"],
           "Self"},
          {"ImageReader", "limits", ~w(self Limits), "()"},
          {"ImageReader", "decode", ["self"], "ImageResult<DynamicImage>"},
          {"DynamicImage", "width", ["self"], "u32"},
          {"DynamicImage", "height", ["self"], "u32"},
          {"DynamicImage", "color", ["self"], "color::ColorType"},
          {"DynamicImage", "crop_imm", ~w(self u32 u32 u32 u32), "DynamicImage"},
          {"DynamicImage", "write_to",
           ["self", %{"binder" => "method", "index" => 0}, "ImageFormat"], "ImageResult<()>"}
        ] do
      case Enum.filter(items, &(&1["owner_name"] == owner and &1["name"] == name)) do
        [%{"restricted" => false, "args" => ^args, "result" => ^out} = item] -> item
        _ -> raise ArgumentError, "unverified raster method #{name}"
      end
    end
  end
end
