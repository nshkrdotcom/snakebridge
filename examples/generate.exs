Code.require_file("paths.exs", __DIR__)
alias SnakeBridge.Compiler.Surface
alias SnakeBridge.Observer.Linked, as: Observer

libraries = JSON.decode!(File.read!("libraries.json"))

files =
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
      prior = JSON.decode!(File.read!(path))["review"]
      diff = SnakeBridge.Compiler.Integration.semantic_diff(prior, review)
      if diff != [], do: IO.inspect(diff, label: "#{language} review changes")
    end

    {:ok, [build]} =
      Surface.emit(plan, System.get_env("SNAKEBRIDGE_" <> String.upcase(language) <> "_PLAN"))

    [wrapper] = build.elixir
    [exports | native] = build.guest

    [
      {path, JSON.encode!(%{review: review, inventory: inventory})},
      {"generated/lib/#{language}.ex", wrapper.source},
      {"generated/#{language}.json", exports.source}
    ] ++
      Enum.map(native, &{"rust/generated/" <> Path.basename(&1.path), &1.source})
  end

# Every requested plan must pass its pin before any output is replaced.
for group <- files, {path, bytes} <- group, do: Observer.publish(path, bytes)
