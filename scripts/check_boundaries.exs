Mix.start()

unless System.get_env("SNAKEBRIDGE_DEPENDENCY_MODE", "source") == "source",
  do: raise("Source boundary checks require SNAKEBRIDGE_DEPENDENCY_MODE=source")

expected = [
  snakebridge_runtime: [:snakepit_core],
  snakebridge_compiler: [],
  snakebridge: [:snakebridge_runtime, :snakebridge_compiler]
]

for {app, required} <- expected do
  group = if app == :snakebridge, do: "apps", else: "core"
  path = Path.join([__DIR__, "..", group, Atom.to_string(app)])
  Mix.Project.in_project(app, path, fn _ ->
    config = Mix.Project.config()
    unless config[:app] == app, do: raise("Wrong source app for #{app}")
    deps = Keyword.get(config, :deps, [])
    names = Enum.map(deps, &elem(&1, 0))
    internal = Enum.filter(names, &String.starts_with?(Atom.to_string(&1), "snake"))

    unless Enum.sort(internal) == Enum.sort(required),
      do: raise("Wrong internal dependencies for #{app}: #{inspect(internal)}")

    if app in [:snakebridge_compiler, :snakebridge_runtime] do
      unless Enum.sort(names) == Enum.sort(required),
        do: raise("Unexpected dependency in independent component #{app}")
    end

    unless Enum.all?([:blitz, :weld], &(&1 not in names)),
      do: raise("Tooling dependency entered #{app}")
  end)
end

IO.puts("Native Mix source dependency boundaries match the three-project composition.")
