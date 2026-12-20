defmodule Reference.LiteTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Lite
  @moduletag :consumer

  defmodule Copy do
    @behaviour Snakepit.Core.Executor
    def invoke(_, request, _), do: Snakepit.Core.Outcome.completed(request, request.operation.payload["args"])
  end

  defmodule Checked do
    @behaviour Snakepit.Core.Executor
    alias Snakepit.Core.{Admission, Outcome}
    def invoke(_, request, opts) do
      authority = %{"authority_id" => "service", "authority_epoch" => "e1"}
      evidence = %Admission.Evidence{
        authority: authority,
        deployment_id: Keyword.fetch!(opts, :deployment_id),
        isolation: Keyword.get(opts, :isolation, :external),
        bindings: Keyword.fetch!(opts, :bindings)
      }
      grant = case Keyword.get(opts, :policy) do
        policy when is_function(policy, 1) -> policy.(request)
        _ -> nil
      end
      case Admission.check(request, authority, evidence, grant) do
        :ok -> Outcome.completed(request, hd(request.operation.payload["args"]))
        {:error, error} -> Outcome.rejected(request, error)
      end
    end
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

  test "generated contract checks deployment evidence, isolation and permission without worker fences" do
    alias Snakepit.Core.{Admission, Requirements, Target}
    descriptor = %{abi: "snakebridge.rust/1", operation_id: "op-norm", interface_id: "if-norm",
                   args: ["String"], result: "String"}
    authority = %{"authority_id" => "service", "authority_epoch" => "e1"}
    contract = %{"operation_id" => "op-norm", "interface_id" => "if-norm"}
    policy = fn request ->
      if request.operation.ref == contract and request.operation.name == "op-norm" do
        %Admission.Grant{authority: authority, deployment_id: "rel-1", request: request, binding_id: "impl"}
      end
    end
    target = %Target{authority_id: "service", selector: {:backend, "rpc"}}
    {:ok, ok_client} = Lite.bind(target, Checked,
      requirements: %Requirements{isolation: :external},
      executor_options: [deployment_id: "rel-1", bindings: %{contract => "impl"}, policy: policy])
    assert %{status: :completed, value: "ok"} =
             SnakeBridge.Runtime.invoke(ok_client.context, descriptor, ["ok"], %{})
    assert %{status: :completed, result_validity: :invalid, value: nil,
             resource_safety: :quarantine, error: %{code: :invalid_foreign_result}} =
      SnakeBridge.Runtime.invoke(ok_client.context, %{descriptor | result: "bool"}, ["ok"], %{})
    {:ok, embedded} = Lite.bind(target, Checked,
      requirements: %Requirements{isolation: :external},
      executor_options: [deployment_id: "rel-1", isolation: :embedded, bindings: %{contract => "impl"}, policy: policy])
    assert %{status: :rejected, error: %{code: :admission_denied}} =
             SnakeBridge.Runtime.invoke(embedded.context, descriptor, ["ok"], %{})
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
