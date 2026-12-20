defmodule SnakeConsumer.CompositionTest do
  use ExUnit.Case, async: true

  @apps ~w(snakepit_core snakepit_worker snakepit_lite snakepit_pool snakepit_managed
           snakepit_grpc snakepit snakebridge_runtime snakebridge_channel snakebridge_compiler
           snakebridge_env snakebridge_observer snakebridge_lite snakebridge)a

  test "both root pairs coexist with one owner of each module and private asset" do
    modules = for app <- @apps do
      assert [_ | _] = Application.spec(app, :modules)
      Application.spec(app, :modules)
    end |> List.flatten()
    assert Enum.uniq(modules) == modules
    assert Application.get_application(Snakepit.Core.Request) == :snakepit_core
    assert Application.get_application(SnakeBridge.Runtime) == :snakebridge_runtime
    assert Application.get_application(SnakeBridge.Guest) == :snakebridge_channel
    for {app, file} <- [snakebridge_runtime: "snakebridge_guest/__init__.py",
                        snakebridge_channel: "snakebridge_channel/__main__.py"] do
      assert [app] == Enum.filter(@apps, &File.regular?(Application.app_dir(&1, "priv/python/" <> file)))
    end
  end
end
