ExUnit.start(exclude: [:slow, :local])
Code.require_file("../fixtures/live.exs", __DIR__)
Code.require_file("../paths.exs", __DIR__)

if System.get_env("SNAKEBRIDGE_FOUNDATION_ASSERTIONS") do
  Code.require_file("../fixtures/foundation/formatter.exs", __DIR__)
  ExUnit.configure(formatters: [ExUnit.CLIFormatter, SnakeBridge.Foundation.Formatter])
end
