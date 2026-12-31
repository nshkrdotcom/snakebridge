Code.require_file("paths.exs", __DIR__)

if Application.get_env(:snakebridge_examples, :custody),
  do: Code.require_file("custody.exs", __DIR__)

Code.require_file("render.ex", __DIR__)
[route | cases] = System.argv()

channel =
  case route do
    "stdio" -> :stdio
    "local" -> if ExamplePaths.windows?(), do: {:local, ExamplePaths.relay()}, else: :local
  end

Render.main(cases, channel)
