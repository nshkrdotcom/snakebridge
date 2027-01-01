Mix.start()

expected = %{
  "core/snakebridge_runtime" => {:snakebridge_runtime, [:snakepit_core]},
  "tools/snakebridge_env" => {:snakebridge_env, []},
  "core/snakebridge_compiler" => {:snakebridge_compiler, []},
  "tools/snakebridge_observer" =>
    {:snakebridge_observer, [:snakebridge_env, :snakebridge_compiler]},
  "apps/snakebridge" => {:snakebridge, [:snakebridge_runtime, :snakepit_core, :snakepit]},
  "integration/consumer" => {:snake_consumer, [:snakebridge]},
  "integration/runtime" =>
    {:snakebridge_runtime_fixture,
     [
       :snakebridge_compiler,
       :snakepit_sub,
       :sub_core,
       :snakepit_pool,
       :snakepit_runtime,
       :snakebridge,
       :snakepit
     ]}
}

root = Path.expand("..", __DIR__)

paths =
  Mix.Project.in_project(:snakebridge_workspace, root, fn _ ->
    Mix.Project.config()[:blitz_workspace][:projects]
  end)

true = Enum.sort(paths) == Enum.sort(Map.keys(expected))

for path <- paths do
  {app, required} = Map.fetch!(expected, path)

  Mix.Project.in_project(app, Path.join(root, path), fn _ ->
    config = Mix.Project.config()
    ^app = config[:app]
    deps = config[:deps]

    selected =
      for {name, requirement, opts} <- deps, name != :ex_doc do
        path = Keyword.fetch!(opts, :path)
        :relative = Path.type(path)
        true = File.regular?(Path.join(path, "mix.exs"))
        true = Version.parse_requirement(requirement) != :error
        false = Keyword.get(opts, :optional, false)
        name
      end

    true = Enum.sort(selected) == Enum.sort(required)

    for dep <- deps, elem(dep, 0) not in selected do
      {:ex_doc, _, [only: :dev, runtime: false]} = dep
      :snakebridge = app
    end

    IO.puts(inspect({app, selected}))
  end)
end
