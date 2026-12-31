defmodule SnakeBridge.SemanticPropertiesTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  alias SnakeBridge.Foundation.SemanticHistory
  @moduletag :slow
  @moduletag :semantic_history
  @moduletag timeout: 600_000

  defp action do
    one_of([
      map(binary(max_length: 64), &%{"kind" => "retain", "bytes_hex" => Base.encode16(&1, case: :lower)}),
      map(list_of(integer(-100_000..100_000), max_length: 32), &%{"kind" => "sort", "values" => &1}),
      constant(%{"kind" => "error"}),
      bind(member_of(~w(size release stale alias)), fn kind -> map(integer(0..127), &%{"kind" => kind, "index" => &1}) end)
    ])
  end

  for language <- ~w(python rust) do
    @language language
    property "#{language} values, native errors, aliases and ownership agree with independent native and pure models" do
      seed = ExUnit.configuration()[:seed]
      output = System.get_env("SNAKEBRIDGE_FOUNDATION_OUTPUT") ||
        Path.join(System.tmp_dir!(), "snakebridge-semantic-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower))
      sources = Map.new(~w(snakebridge snakepit sub), fn name ->
        root = if name == "snakebridge", do: Path.expand("../.."), else: Path.expand("../../../" <> name)
        {name, SnakeBridge.Qualification.Manifest.tree!(root)}
      end)
      source_identity = sources |> SnakeBridge.Qualification.Manifest.canonical() |> SnakeBridge.Qualification.Manifest.hash()
      check all tail <- list_of(action(), max_length: 19), max_runs: 100 do
        actions = [%{"kind" => "retain", "bytes_hex" => "00ff"} | tail]
        assert :ok == SemanticHistory.check!(@language, actions, seed, output, source_identity)
      end
    end
  end
end
