Code.require_file("paths.exs", __DIR__)

alias SnakeBridge.Compiler.Linked, as: Compiler
alias SnakeBridge.Observer.Linked, as: Observer

if "python" in System.argv() do
  rows = [~w(render markdown markdown string string)]
  evidence = Observer.python(Path.expand(MarkdownPaths.python()), rows)
  {source, exports} = Compiler.compile("PythonMarkdown", "python", rows, evidence)
  Observer.publish("generated/lib/python.ex", source)
  Observer.publish("generated/python.json", exports)
end

if "rust" in System.argv() do
  functions =
    Observer.rust(
      MarkdownPaths.binary("debug/snakebridge-rust-observer"),
      "rust/src/lib.rs",
      "markdown_api",
      ["render"]
    )

  {source, exports, main} = Compiler.rust("RustMarkdown", functions, %{})
  Observer.publish("generated/lib/rust.ex", source)
  Observer.publish("generated/rust.json", exports)
  Observer.publish("rust/generated/main.rs", main)
end
