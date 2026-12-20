defmodule Reference.LiteTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Lite
  @moduletag :consumer

  defmodule Copy do
    @behaviour Snakepit.Core.Executor
    def invoke(_, request, _), do: Snakepit.Core.Outcome.completed(request, request.operation.payload["args"])
  end

  test "an invoke-only backend needs no worker and rejects resource controls before dispatch" do
    target = %Snakepit.Core.Target{authority_id: "app", selector: {:backend, "copy"}}
    assert {:ok, client} = Lite.bind(target, Copy)
    assert {:error, %{code: :unsupported_capability}} =
      SnakeBridge.Runtime.open_scope(client.context, "owner")
    assert {:error, %{code: :unsupported_capability}} =
      SnakeBridge.Context.with_result_policy(client.context, :ref)
    assert :ok = Lite.stop(client)
  end

  test "unsupported custody, embedded Python and remote authority do not start children" do
    host = start_supervised!({DynamicSupervisor, strategy: :one_for_one})
    assert {:error, %{code: :managed_custody_required}} =
             Lite.connect(host, :python, custody: :sub_independent)
    assert {:error, %{code: :unsupported_language}} =
             Lite.connect(host, :python, transport: :nif, custody: :embedded)
    assert {:error, %{code: :invalid_deployment}} =
             Lite.connect(host, :rust, node: "other-authority")
    assert {:error, %{code: :not_implemented}} =
             Lite.connect(host, :rust, transport: :nif, custody: :embedded)
    assert %{active: 0} = DynamicSupervisor.count_children(host)
  end
end
