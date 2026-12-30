defmodule SnakeConsumer.CompositionTest do
  use ExUnit.Case, async: true

  test "Full includes Direct without optional runtime or build tooling" do
    apps = ~w(snakepit_core snakepit snakebridge_runtime snakebridge)a
    modules = Enum.flat_map(apps, fn app -> assert [_ | _] = Application.spec(app, :modules) end)
    assert Enum.uniq(modules) == modules
    assert Application.get_application(Snakepit.Core.Request) == :snakepit_core
    assert Application.get_application(SnakeBridge.Runtime) == :snakebridge_runtime
    assert Application.get_application(SnakeBridge.Direct) == :snakebridge
    started = Application.started_applications() |> Enum.map(&elem(&1, 0))
    assert Enum.all?(apps, &(&1 in started))

    refute Enum.any?(
             [
               :snakepit_pool,
               :snakepit_runtime,
               :snakepit_sub,
               :sub,
               :sub_host,
               :sub_agent,
               :sub_ind_core,
               :sub_ind,
               :sub_remote,
               :sub_ind_remote,
               :snakebridge_env,
               :snakebridge_compiler,
               :snakebridge_observer,
               :pythonx
             ],
             &(&1 in started)
           )
  end
end
