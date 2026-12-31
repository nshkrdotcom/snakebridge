defmodule SnakeBridge.ConsumerHistoriesTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Foundation.ConsumerHistory
  alias SnakeBridge.Qualification.Manifest
  @moduletag :slow
  @moduletag :consumer
  @moduletag timeout: 240_000

  @tag foundation_witness: "mixed_generated,two_catalogs"
  test "two live generated languages retain distinct catalogs and reject cross-owner resources" do
    retain("mixed-catalogs", ConsumerHistory.mixed())
  end

  @tag foundation_witness: "pool_selected,pool_disabled"
  test "the public pool-disabled facade and separately selected pools reach the same original guests" do
    retain("selected-pools", ConsumerHistory.pools())
  end

  defp retain(name, result) do
    output = System.get_env("SNAKEBRIDGE_FOUNDATION_OUTPUT") ||
      Path.join(System.tmp_dir!(), "snakebridge-consumers-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower))
    File.mkdir_p!(output)
    Manifest.write!(Path.join(output, name <> ".json"), %{"schema" => "snakebridge.consumers.assertions/1",
      "state" => "executed_passed", "source_identity" => SnakeBridge.Foundation.Source.current_identities!(), "seed" => ExUnit.configuration()[:seed], "observations" => result})
  end
end
