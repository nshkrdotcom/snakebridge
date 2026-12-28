alias SnakeBridge.Compiler.Surface
alias SnakeBridge.Observer.Linked, as: Observer

Code.require_file("paths.exs", __DIR__)

files =
  for language <- System.argv() do
    entry = ExamplePaths.library(language)

    spec = Observer.library(entry, __DIR__)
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

    outputs =
      [
        {path,
         SnakeBridge.Compiler.Identity.ordered_json(%{review: review, inventory: inventory})},
        {"generated/lib/#{language}.ex", wrapper.source},
        {"generated/#{language}.json", exports.source}
      ] ++
        Enum.map(native, &{"rust/generated/" <> Path.basename(&1.path), &1.source})

    {entry, build.report, outputs}
  end

# Every requested plan must pass its pin before any output is replaced.
for {_, _, group} <- files, {path, bytes} <- group, do: Observer.publish(path, bytes)

for {entry, report, [_, {wrapper, _}, {exports, _} | native]} <- files do
  lang = entry["language"]

  {exe, digest} =
    Observer.build_guest(
      entry,
      __DIR__,
      Enum.map(native, fn {file, _} -> Path.expand(file) end),
      report
    )

  Observer.seal(lang, Path.expand(exe), digest, wrapper, exports)
end
