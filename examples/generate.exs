Code.require_file("paths.exs", __DIR__)
alias SnakeBridge.Compiler.{LinkedFrontend, Surface}
alias SnakeBridge.Observer.Linked, as: Observer

for language <- System.argv() do
  {kind, module, inventory, policy} =
    case language do
      "python" ->
        modules =
          Observer.python_inventory(
            Path.expand(ExamplePaths.python()),
            ~w(markdown orjson gzip PIL.Image)
          )

        {:python, "PythonExamples", modules,
         %{
           rename: %{["markdown", "markdown"] => "render"},
           types: %{
             ["orjson", "loads"] => {"bytes", "json"},
             ["orjson", "dumps"] => {"json", "bytes"},
             ["gzip", "compress"] => {"bytes", "bytes"}
           }
         }}

      "rust" ->
        modules =
          Observer.rust_inventory(ExamplePaths.observer(), "rust/Cargo.toml", %{
            "example_api" => "src/lib.rs",
            "serde_json" => "src/de.rs",
            "flate2::read" => "src/gz/read.rs",
            "image" => "src/io/free_functions.rs"
          })

        {:rust, "RustExamples", modules,
         %{"serde_json" => :deserialize_json, "flate2::read" => :reader, "image" => :mime_type}}
    end

  {:ok, plan} = LinkedFrontend.plan(kind, module, inventory, policy)
  review = Surface.review(plan)

  Observer.publish(
    "generated/#{language}.review.json",
    JSON.encode!(%{review: review, inventory: inventory})
  )

  {:ok, [build]} =
    Surface.emit(plan, System.get_env("SNAKEBRIDGE_" <> String.upcase(language) <> "_PLAN"))

  [wrapper] = build.elixir
  [exports | native] = build.guest
  Observer.publish("generated/lib/#{language}.ex", wrapper.source)
  Observer.publish("generated/#{language}.json", exports.source)

  for file <- native,
      do: Observer.publish("rust/generated/" <> Path.basename(file.path), file.source)
end
