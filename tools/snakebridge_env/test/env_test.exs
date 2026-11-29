defmodule SnakeBridge.EnvTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Env

  test "existing resolution never silently chooses an interpreter" do
    assert {:error, _} = Env.resolve(%Env.Spec{})
    assert {:error, _} = Env.resolve(%Env.Spec{python: "/nonexistent/snakebridge/python"})
    assert {:ok, []} = Env.preparation_plan(%Env.Spec{provider: :existing})
  end

  test "compatibility approval is bound to generation and exact fence" do
    fence = %{"worker_id" => "one", "session_id" => "session"}
    assert {:ok, approval} = Env.Compatibility.approve("generation", fence, %{}, fn _, _, _ -> {:ok, %{"api" => "approved"}} end)
    assert {:ok, %{"api" => "approved"}} = Env.Compatibility.claims(approval, "generation", fence)
    assert {:error, :stale_compatibility_approval} = Env.Compatibility.claims(approval, "other", fence)
    assert Env.Compatibility.approvals([approval]) == %{"generation" => [fence]}
  end
end
