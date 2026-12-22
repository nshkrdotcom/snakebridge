Mix.start()

expected = [
  snakebridge_runtime: [:snakepit_core],
  snakebridge_env: [],
  snakebridge_compiler: [],
  snakebridge_observer: [:snakebridge_env, :snakebridge_compiler],
  snakebridge_direct: [:snakebridge_env, :snakebridge_runtime, :snakepit_core, :snakepit_direct],
  snakebridge: [:snakebridge_direct, :snakebridge_runtime, :snakepit_core, :snakepit]
]

optional = %{
  snakebridge_direct: [:pythonx],
  snakepit_direct: [:snakepit_managed],
  snakepit_sub: [:sub_ind]
}

root = Path.expand("..", __DIR__)
paths = Path.wildcard(Path.join(root, "{core,apps,extensions,tools}/*/mix.exs"))

true =
  Enum.sort(Enum.map(paths, &Path.basename(Path.dirname(&1)))) ==
    Enum.sort(Enum.map(Keyword.keys(expected), &Atom.to_string/1))

for {app, required} <- expected do
  [path] = Enum.filter(paths, &(Path.basename(Path.dirname(&1)) == Atom.to_string(app)))

  Mix.Project.in_project(app, Path.dirname(path), fn _ ->
    config = Mix.Project.config()
    ^app = config[:app]
    deps = config[:deps]

    graph =
      for {name, opts} <- deps, is_list(opts) do
        path = Keyword.fetch!(opts, :path)
        :relative = Path.type(path)
        true = File.regular?(Path.join(path, "mix.exs"))
        {name, Keyword.get(opts, :optional, false)}
      end

    selected = for {dep, false} <- graph, do: dep
    opts = for {dep, true} <- graph, do: dep
    extras = for {dep, _, flags} <- deps, flags[:optional], do: dep
    true = Enum.sort(selected) == Enum.sort(required)
    true = Enum.sort(opts ++ extras) == Map.get(optional, app, [])

    for dep <- deps, elem(dep, 0) not in (required ++ opts ++ extras) do
      true =
        elem(dep, 0) in Map.get(
          %{
            snakepit: [:telemetry, :ex_doc],
            snakebridge: [:ex_doc],
            snakepit_jobs: [:exqlite],
            snakepit_grpc: [:mint, :jason, :grpc, :protobuf]
          },
          app,
          []
        )
    end

    IO.inspect({app, selected, opts ++ extras})
  end)
end
