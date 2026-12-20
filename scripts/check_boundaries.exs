Mix.start()

expected = [
  snakebridge_lite: [:snakebridge_runtime, :snakepit_lite],
  snakebridge_channel: [:snakebridge_runtime, :snakebridge_env],
  snakebridge_runtime: [:snakepit_core],
  snakebridge_compiler: [],
  snakebridge_env: [],
  snakebridge_observer: [:snakebridge_env, :snakebridge_compiler],
  snakebridge: [
    :snakepit,
    :snakebridge_channel,
    :snakebridge_runtime,
    :snakebridge_compiler,
    :snakebridge_env,
    :snakebridge_observer
  ]
]

for {app, required} <- expected do
  group =
    cond do
      app in [:snakebridge, :snakebridge_lite] -> "apps"
      app in [:snakebridge_env, :snakebridge_observer] -> "tools"
      true -> "core"
    end

  path = Path.join([__DIR__, "..", group, Atom.to_string(app)])

  Mix.Project.in_project(app, path, fn _ ->
    config = Mix.Project.config()
    unless config[:app] == app, do: raise("Wrong source app for #{app}")
    deps = Keyword.get(config, :deps, [])
    names = Enum.map(deps, &elem(&1, 0))
    internal = Enum.filter(names, &String.starts_with?(Atom.to_string(&1), "snake"))

    unless Enum.sort(internal) == Enum.sort(required),
      do: raise("Wrong internal dependencies for #{app}: #{inspect(internal)}")

    if app in [
         :snakebridge_lite, :snakebridge_channel,
         :snakebridge_compiler,
         :snakebridge_runtime,
         :snakebridge_env,
         :snakebridge_observer
       ] do
      unless Enum.sort(names) == Enum.sort(required),
        do: raise("Unexpected dependency in independent component #{app}")
    end

    unless Enum.all?([:blitz, :weld], &(&1 not in names)),
      do: raise("Tooling dependency entered #{app}")
  end)
end

IO.puts("Native Mix source dependency boundaries match the Lite and Full source graph.")


root = Path.expand("..", __DIR__)
modules = for path <- Path.wildcard(Path.join(root, "{apps,core,tools}/*/lib/**/*.ex")),
              [_, name] <- Regex.scan(~r/^\s*defmodule\s+([A-Za-z0-9_.]+)\s+do/m, File.read!(path)),
              do: {name, path}
for {name, paths} <- Enum.group_by(modules, &elem(&1, 0), &elem(&1, 1)), length(paths) != 1,
  do: raise("Duplicate source module #{name}: #{inspect(paths)}")
assets = Path.wildcard(Path.join(root, "{apps,core,tools}/*/priv/python/*/__init__.py"))
for {name, paths} <- Enum.group_by(assets, &(Path.basename(Path.dirname(&1)))), length(paths) != 1,
  do: raise("Duplicate Python package #{name}: #{inspect(paths)}")
