Code.require_file("paths.exs", __DIR__)
alias SnakeBridge.Compiler.Surface
alias SnakeBridge.Observer.Linked, as: Observer

libraries = JSON.decode!(File.read!("libraries.json"))

for language <- System.argv() do
  entry = Enum.find(libraries, &(&1["language"] == language))

  tool =
    case language do
      "python" -> Path.expand(ExamplePaths.python())
      "rust" -> ExamplePaths.observer()
    end

  spec = Observer.library(entry, tool, __DIR__)
  inventory = spec.observation["modules"]
  mode = if Map.has_key?(spec, :preferred), do: :preferred, else: :full
  {:ok, plan} = Surface.plan([spec], mode)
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
