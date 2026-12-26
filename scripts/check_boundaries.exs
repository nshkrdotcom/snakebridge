Mix.start()

expected = [
  snakebridge_runtime: [:snakepit_core],
  snakebridge_env: [],
  snakebridge_compiler: [],
  snakebridge_observer: [:snakebridge_env, :snakebridge_compiler],
  snakebridge: [:snakebridge_runtime, :snakepit_core, :snakepit]
]

optional = %{}

root = Path.expand("..", __DIR__)

paths =
  Mix.Project.in_project(:snakebridge_workspace, root, fn _ ->
    Mix.Project.config()[:blitz_workspace][:projects]
  end)

true =
  Enum.sort(Enum.map(paths, &Path.basename/1)) ==
    Enum.sort(Enum.map(Keyword.keys(expected), &Atom.to_string/1))

for {app, required} <- expected do
  [path] = Enum.filter(paths, &(Path.basename(&1) == Atom.to_string(app)))

  Mix.Project.in_project(app, Path.join(root, path), fn _ ->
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
      true = app == :snakebridge and elem(dep, 0) == :ex_doc
    end

    IO.puts(inspect({app, selected, opts ++ extras}))
  end)
end
