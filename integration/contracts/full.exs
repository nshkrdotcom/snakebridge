# Shared source-owned consumer used by both this public entrypoint and Q-32.
# The SP2 two-process/one-Port assumption is replaced by actual SP3 native
# allocation, distinct catalog/resource identity, and original cleanup proofs.
Code.require_file("fixtures/live.exs", __DIR__)
observations = SnakeBridge.Foundation.PublicConsumers.run()
IO.puts(JSON.encode!(%{schema: "snakebridge.public-consumers/1", state: "executed_passed", observations: observations}))
