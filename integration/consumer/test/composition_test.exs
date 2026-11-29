defmodule SnakeConsumer.CompositionTest do
  use ExUnit.Case, async: true

  @private_apps ~w(snakepit_core snakepit_worker snakepit_grpc snakepit_pool
                   snakebridge_runtime snakebridge_compiler)a

  test "only the two product applications supply the contract and guest" do
    assert Application.spec(:snakepit, :vsn) != nil
    assert Application.spec(:snakebridge, :vsn) != nil

    for app <- @private_apps ++ [:weld, :blitz] do
      assert :code.where_is_file(String.to_charlist("#{app}.app")) == :non_existing
    end

    pit_modules = Application.spec(:snakepit, :modules)
    bridge_modules = Application.spec(:snakebridge, :modules)
    assert pit_modules != []
    assert bridge_modules != []
    assert MapSet.disjoint?(MapSet.new(pit_modules), MapSet.new(bridge_modules))

    contract_modules =
      Enum.filter(pit_modules, &String.starts_with?(Atom.to_string(&1), "Elixir.Snakepit"))

    assert contract_modules != []

    refute Enum.any?(bridge_modules, fn module ->
             String.starts_with?(Atom.to_string(module), "Elixir.Snakepit")
           end)

    for module <- contract_modules do
      assert Code.ensure_loaded?(module)
      beam = module |> :code.which() |> List.to_string() |> Path.expand()
      assert Path.dirname(beam) == Path.expand(Application.app_dir(:snakepit, "ebin"))
    end

    bridge_priv = Application.app_dir(:snakebridge, "priv")
    assert File.dir?(Path.join(bridge_priv, "python/snakebridge_guest"))
    assert Path.wildcard(Path.join(bridge_priv, "python/snakebridge_guest/*.py")) != []
    assert File.regular?(Path.join(bridge_priv, "python/snakebridge_channel/__main__.py"))
    assert File.regular?(Path.join(bridge_priv, "python/snakebridge_observe/__main__.py"))
    assert Path.wildcard(Application.app_dir(:snakepit, "priv/**/*.py")) == []
    assert File.regular?(Application.app_dir(:snakepit, "priv/proto/snakepit_channel.proto"))
  end
end
