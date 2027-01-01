defmodule SnakeBridge.ConsumerHistoriesTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Foundation.ConsumerHistory
  @moduletag :slow
  @moduletag :consumer
  @moduletag timeout: 240_000

  test "two live generated languages retain distinct catalogs and reject cross-owner resources" do
    assert ConsumerHistory.mixed()
  end

  test "the public pool-disabled facade and separately selected pools reach the same original guests" do
    assert ConsumerHistory.pools()
  end
end
