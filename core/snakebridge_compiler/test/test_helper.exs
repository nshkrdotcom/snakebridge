ExUnit.start()

if System.get_env("SNAKEBRIDGE_FOUNDATION_ASSERTIONS") do
  Code.require_file("../../../integration/contracts/fixtures/foundation/formatter.exs", __DIR__)
  ExUnit.configure(formatters: [ExUnit.CLIFormatter, SnakeBridge.Foundation.Formatter])
end
