Code.require_file("paths.exs", __DIR__)

alias SnakeBridge.Compiler.Static, as: Compiler
alias SnakeBridge.Observer.Linked, as: Observer

if "python" in System.argv() do
  rows = [
    ~w(render markdown markdown string string),
    ~w(compact_json media_api compact_json bytes bytes),
    ~w(compress media_api Archive.compress bytes bytes),
    ~w(decompress media_api Archive.decompress bytes bytes),
    ~w(thumbnail media_api thumbnail bytes bytes)
  ]

  evidence = Observer.python(Path.expand(MarkdownPaths.python()), rows)
  {source, exports} = Compiler.python("PythonExamples", rows, evidence)
  Observer.publish("generated/lib/python.ex", source)
  Observer.publish("generated/python.json", exports)
end

if "rust" in System.argv() do
  functions =
    Observer.rust(
      MarkdownPaths.observer(),
      "rust/src/lib.rs",
      "markdown_api",
      ~w(render compact_json compress decompress thumbnail)
    )

  {source, exports, main} = Compiler.rust("RustExamples", functions, %{})
  Observer.publish("generated/lib/rust.ex", source)
  Observer.publish("generated/rust.json", exports)
  Observer.publish("rust/generated/main.rs", main)
end
