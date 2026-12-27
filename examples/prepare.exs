Code.require_file("paths.exs", __DIR__)

for lang <- System.argv() do
  exe =
    case lang do
      "python" ->
        SnakeBridge.Observer.Linked.executable(ExamplePaths.library(lang), __DIR__)

      "rust" ->
        ExamplePaths.guest()
    end

  digest = SnakeBridge.Launch.artifact!(lang, exe)

  SnakeBridge.Observer.Linked.seal(
    lang,
    Path.expand(exe),
    digest,
    "generated/lib/#{lang}.ex",
    "generated/#{lang}.json"
  )
end
