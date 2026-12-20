# Run from an isolated installed consumer after the same generation is packaged.
# Arguments are relative paths inside the staged release, including the venv.
Code.require_file("routes.exs", __DIR__)
alias Reference.Routes
[python, rust, modules, docs, table] = System.argv()
root = File.cwd!()
for path <- [python, rust, modules, docs, table] do
  unless Path.type(path) == :relative and ".." not in Path.split(path) and File.exists?(path),
    do: raise("consumer inputs must be staged under the working directory")
end
for module <- [SnakeBridge.Lite, Snakepit.Worker.Direct, Reference.Hex, Reference.Rust, Reference.Python] do
  beam = module |> :code.which() |> to_string() |> Path.expand()
  unless File.regular?(beam) and String.starts_with?(beam, root <> "/"), do: raise("unexpected dependency origin")
end
for module <- ~w(Reference.Python Reference.Rust Reference.Hex) do
  unless File.regular?(Path.join(docs, module <> ".html")), do: raise("missing release docs")
end
{:ok, host} = DynamicSupervisor.start_link(strategy: :one_for_one)
paths = %{python: Path.expand(python), rust: Path.expand(rust), modules: Path.expand(modules), table: Path.expand(table)}
for {lang, wire} = route <- Routes.all() do
  options = Routes.options(route, "staged-#{lang}-#{wire}", paths)
  # Exercise the advertised defaults with no explicit custody or transport.
  options = if wire == :stdio, do: options, else: Keyword.drop(options, [:transport, :custody])
  {:ok, client} = SnakeBridge.Lite.connect(host, lang, options)
  try do
    expected = Atom.to_string(wire)
    %{status: :completed, value: ^expected} = Routes.call(route, client, :channel, [])
    case lang do
      :python ->
        %{value: %Snakepit.Core.Value.Bytes{data: <<8, 42>>}} =
          Reference.Python.encode_int(client.context, [42], %{})
      :rust ->
        %{value: %{"first_zero" => 1}} = Reference.Hex.decode(client.context, "ff00")
    end
    IO.puts("B5 #{lang}/#{wire}")
  after
    :ok = SnakeBridge.Lite.stop(client)
  end
end
