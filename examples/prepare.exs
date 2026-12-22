Code.require_file("paths.exs", __DIR__)

for lang <- System.argv() do
  {exe, driver} =
    case lang do
      "python" -> {MarkdownPaths.python(), "../python/src/snakebridge_guest/linked.py"}
      "rust" -> {MarkdownPaths.binary("release/markdown-guest"), "rust/generated/main.rs"}
    end

  digest = SnakeBridge.Launch.artifact!(lang, exe)

  SnakeBridge.Observer.Linked.seal(
    lang,
    Path.expand(exe),
    digest,
    "generated/lib/#{lang}.ex",
    "generated/#{lang}.json",
    driver
  )
end
