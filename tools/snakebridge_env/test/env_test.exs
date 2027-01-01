defmodule SnakeBridge.EnvTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Env

  test "existing resolution never silently chooses an interpreter" do
    assert {:error, _} = Env.resolve(%Env.Spec{})
    assert {:error, _} = Env.resolve(%Env.Spec{python: "/nonexistent/snakebridge/python"})
    assert {:ok, []} = Env.preparation_plan(%Env.Spec{provider: :existing})
  end

  test "compatibility approval binds deployment, authority and per-operation contract" do
    authority = %{"authority_id" => "service", "authority_epoch" => "e1"}

    contract = %{
      "operation_id" => "op-1",
      "interface_id" => "47065f3691f571167950c169e848aca5c5ff2ed06129382bb967a1cbb73cd854"
    }

    assert {:ok, approval} =
             Env.Compatibility.approve(
               "release-1",
               authority,
               %{contract => "native-1"},
               %{},
               fn _, _, _, _ ->
                 {:ok, %{"api" => "approved"}}
               end
             )

    assert {:ok,
            %{
              deployment_id: "release-1",
              contract: ^contract,
              binding_id: "native-1",
              claims: %{"api" => "approved"}
            }} =
             Env.Compatibility.permit(approval, contract, authority)

    assert {:error, :unapproved_contract} =
             Env.Compatibility.permit(
               approval,
               %{
                 "operation_id" => "op-2",
                 "interface_id" =>
                   "96e4a49bf262fe5c71e1a064bbcb2a52d85d333e1d8a7bf94b01ee2146122b5e"
               },
               authority
             )

    assert {:error, :stale_compatibility_approval} =
             Env.Compatibility.permit(
               approval,
               contract,
               Map.put(authority, "authority_epoch", "e2")
             )
  end
end
