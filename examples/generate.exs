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
  {:ok, plan} = Surface.plan([spec], :preferred)
  review = Surface.review(plan)

  path = "generated/#{language}.review.json"

  if File.regular?(path) do
    [prior] = JSON.decode!(File.read!(path))["review"]["libraries"]
    [current] = review.libraries
    diff = SnakeBridge.Compiler.Integration.semantic_diff(prior["public_api"], current.public_api)

    if diff.added != [] or diff.removed != [],
      do: IO.inspect(Map.take(diff, [:added, :removed]), label: "#{language} public API changes")
  end

  {:ok, [build]} =
    Surface.emit(plan, System.get_env("SNAKEBRIDGE_" <> String.upcase(language) <> "_PLAN"))

  Observer.publish(path, JSON.encode!(%{review: review, inventory: inventory}))
  [wrapper] = build.elixir
  [exports | native] = build.guest
  Observer.publish("generated/lib/#{language}.ex", wrapper.source)
  Observer.publish("generated/#{language}.json", exports.source)

  for file <- native,
      do: Observer.publish("rust/generated/" <> Path.basename(file.path), file.source)
end
