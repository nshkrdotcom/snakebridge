{:ok, _} = Application.ensure_all_started(:snakebridge)
{:ok, _} = Application.ensure_all_started(:snakepit_sub)
Code.require_file("fixtures/live.exs", __DIR__)

mixed = SnakeBridge.Foundation.ConsumerHistory.mixed()
pools = SnakeBridge.Foundation.ConsumerHistory.pools()
IO.puts(JSON.encode!(%{schema: "snakebridge.full-consumer/1", state: "executed_passed",
  mixed_generated_and_distinct_catalogs: mixed, explicit_pools: pools}))
