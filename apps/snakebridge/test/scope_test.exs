defmodule SnakeBridge.ScopeTest do
  use ExUnit.Case, async: false
  alias Snakepit.Contract.{Error, Outcome}

  test "copying a context cannot authorize another caller to submit or close" do
    registry = __MODULE__.Names
    start_supervised!({Snakepit.Runtime, registry: registry, authority: "host", pools: ["work"]})
    server = Snakepit.Runtime.pool(registry, "work")
    {:ok, scope} = Snakepit.open_scope(server)
    context = SnakeBridge.Context.new(server, 30_000, scope)

    task =
      Task.async(fn ->
        {SnakeBridge.call(context, "math", "sqrt", [4]), Snakepit.close_scope(server, scope)}
      end)

    assert {%Outcome{status: :rejected, error: %Error{code: :not_owner}},
            {:error, %Error{code: :not_owner}}} = Task.await(task)

    assert :ok = Snakepit.close_scope(server, scope)
  end
end
