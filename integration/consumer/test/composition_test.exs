defmodule SnakeConsumer.CompositionTest do
  use ExUnit.Case, async: true

  test "Full includes Direct without mandatory Jobs storage or tooling" do
    apps = ~w(snakepit_core snakepit_worker snakepit_direct snakepit_pool snakepit_managed snakepit_sub snakepit_grpc snakepit snakebridge_runtime snakebridge_env snakebridge_direct snakebridge)a
    modules=Enum.flat_map(apps,fn app -> assert [_|_]=Application.spec(app,:modules) end)
    assert Enum.uniq(modules)==modules
    assert Application.get_application(Snakepit.Core.Request)==:snakepit_core
    assert Application.get_application(SnakeBridge.Runtime)==:snakebridge_runtime
    assert Application.get_application(SnakeBridge.Direct)==:snakebridge_direct
    started=Application.started_applications() |> Enum.map(&elem(&1,0))
    assert Enum.all?(apps,&(&1 in started))
    refute Enum.any?([:exqlite,:snakepit_jobs,:snakebridge_compiler,:snakebridge_observer,:pythonx],&(&1 in started))
  end
end
