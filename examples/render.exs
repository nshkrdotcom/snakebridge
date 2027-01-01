Code.require_file("paths.exs", __DIR__)
Code.require_file("../scripts/fixture_installation.exs", __DIR__)

if Application.get_env(:snakebridge_examples, :custody),
  do: Code.require_file("custody.exs", __DIR__)

Code.require_file("render.ex", __DIR__)
[route | cases] = System.argv()

channel =
  case route do
    "stdio" -> :stdio
    "local" -> if ExamplePaths.windows?(), do: {:local, ExamplePaths.relay()}, else: :local
  end

observations = Render.main(cases, channel)

if output = System.get_env("SNAKEBRIDGE_FOUNDATION_EXAMPLE_OUTPUT") do
  true = Path.type(output) == :absolute
  File.open!(output, [:write, :binary, :exclusive], fn io ->
    :ok = IO.binwrite(io, JSON.encode!(%{schema: "snakebridge.examples.assertions/1",
      state: "executed_passed", route: route, examples: observations}))
    :ok = :file.sync(io)
  end)
end
