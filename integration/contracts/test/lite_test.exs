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
    alias Snakepit.Core.{Admission, Catalog, Outcome, Principal, Settlement}
    def invoke(_, request, opts) do
      # Fixture-owned release and principal. Only dispatch receives native arguments.
      authority = %{"authority_id" => "service", "authority_epoch" => "e1"}
      catalog = Keyword.fetch!(opts, :catalog)
      evidence = %Admission.Evidence{authority: authority, deployment_id: catalog.deployment_id,
        isolation: Keyword.get(opts, :isolation, :external), bindings: Catalog.bindings(catalog)}
      with {:ok, prepared} <- Catalog.prepare(catalog, request),
           access = Admission.access(Principal.local(), prepared),
           grant = %Admission.Grant{authority: authority, deployment_id: catalog.deployment_id,
             request: request, access: access},
           :ok <- Admission.check(request, authority, access, evidence, grant) do
        value = hd(prepared.operation.payload["args"])
        Outcome.completed(request, if(value == "bad", do: false, else: value))
        |> Settlement.assess(prepared.definition)
      else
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
    alias Snakepit.Core.{Catalog, Definition, OperationRef, Requirements, Target}
    ref = OperationRef.new("op-norm", "if-norm")
    native = %{abi: "snakebridge.rust/1", operation_id: "op-norm", interface_id: "if-norm",
               args: ["String"], result: "String"}
    definition = %Definition{ref: ref, binding_id: "impl", adapter: SnakeBridge.Authority,
      spec: %{shared: false, native: native}}
    {:ok, catalog} = Catalog.new("approved", "rel-1", [definition])
    target = %Target{authority_id: "service", selector: {:backend, "rpc"}}
    make = fn isolation ->
      {:ok, client} = Lite.bind(target, Checked, requirements: %Requirements{isolation: :external},
        executor_options: [catalog: catalog, isolation: isolation])
      client.context
    end
    ctx = make.(:external)
    assert %{status: :completed, result_validity: :valid, value: "ok"} =
      SnakeBridge.Runtime.generated(ctx, ref, ["ok"])
    assert %{status: :completed, result_validity: :invalid, value: nil,
             resource_safety: :quarantine, error: %{code: :invalid_foreign_result}} =
      SnakeBridge.Runtime.generated(ctx, ref, ["bad"])
    assert %{status: :rejected} = SnakeBridge.Runtime.generated(ctx, ref, [42])
    assert %{status: :rejected} = SnakeBridge.Runtime.invoke(ctx, native, ["ok"], %{})
    assert %{status: :rejected, error: %{code: :admission_denied}} =
      SnakeBridge.Runtime.generated(make.(:embedded), ref, ["ok"])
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
