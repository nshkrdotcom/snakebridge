defmodule Reference.DirectTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Direct
  alias Snakepit.Core.Outcome
  @moduletag :consumer

  defmodule Copy do
    @behaviour Snakepit.Core.Executor
    def invoke(_, request, _),
      do: Outcome.completed(request, request.operation.payload["args"])
  end

  defmodule Checked do
    @behaviour Snakepit.Core.Executor
    alias Snakepit.Core.{Admission, Catalog, Principal, Settlement}

    def invoke(_, request, opts) do
      # Fixture-owned release and principal. Only dispatch receives native arguments.
      authority = %{"authority_id" => "service", "authority_epoch" => "e1"}
      catalog = Keyword.fetch!(opts, :catalog)

      evidence = %Admission.Evidence{
        authority: authority,
        deployment_id: catalog.deployment_id,
        isolation: Keyword.get(opts, :isolation, :external),
        bindings: Catalog.bindings(catalog)
      }

      with {:ok, prepared} <- Catalog.prepare(catalog, request),
           access = Admission.access(Principal.local(), prepared),
           grant = %Admission.Grant{
             authority: authority,
             deployment_id: catalog.deployment_id,
             request: request,
             access: access
           },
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
    assert {:ok, client} = SnakeBridge.Context.new(target, executor: Copy)

    assert {:error, %{code: :unsupported_capability}} =
             SnakeBridge.Runtime.open_scope(client, "owner")

    assert {:error, %{code: :unsupported_capability}} =
             SnakeBridge.Context.with_result_policy(client, :ref)
  end

  test "generated contract checks deployment evidence, isolation and permission without worker fences" do
    alias Snakepit.Core.{Catalog, Definition, OperationRef, Requirements, Target}

    ref =
      OperationRef.new(
        "op-norm",
        "ffe8c728514df04628cd58b1cb4570b60f9aed202d74858356c4a795998680c4"
      )

    native = %{
      abi: "snakebridge.rust/1",
      operation_id: "op-norm",
      interface_id: "ffe8c728514df04628cd58b1cb4570b60f9aed202d74858356c4a795998680c4",
      args: ["String"],
      result: "String"
    }

    definition = %Definition{
      ref: ref,
      binding_id: "impl",
      adapter: SnakeBridge.Authority,
      spec: %{shared: false, native: native}
    }

    {:ok, catalog} = Catalog.new("approved", "rel-1", [definition])
    target = %Target{authority_id: "service", selector: {:backend, "rpc"}}

    make = fn isolation ->
      {:ok, client} =
        SnakeBridge.Context.new(target,
          executor: Checked,
          requirements: %Requirements{isolation: :external},
          executor_options: [catalog: catalog, isolation: isolation]
        )

      client
    end

    ctx = make.(:external)

    assert %{status: :completed, result_validity: :valid, value: "ok"} =
             SnakeBridge.Runtime.call(ctx, ref, %{"arg0" => "ok"}, :copy)

    assert %{
             status: :completed,
             result_validity: :invalid,
             value: nil,
             resource_safety: :quarantine,
             error: %{code: :invalid_foreign_result}
           } =
             SnakeBridge.Runtime.call(ctx, ref, %{"arg0" => "bad"}, :copy)

    assert %{status: :rejected} = SnakeBridge.Runtime.call(ctx, ref, %{"arg0" => 42}, :copy)
    assert %{status: :rejected} = SnakeBridge.Runtime.invoke(ctx, native, ["ok"], %{})

    assert %{status: :rejected, error: %{code: :admission_denied}} =
             SnakeBridge.Runtime.call(make.(:embedded), ref, %{"arg0" => "ok"}, :copy)
  end

  test "unsupported custody, embedded Python and remote authority do not start children" do
    host = start_supervised!({DynamicSupervisor, strategy: :one_for_one})

    for extra <- [
          [custody: :sub_independent],
          [transport: :nif],
          [node: "other-authority"],
          [guest: :raw]
        ] do
      assert {:error, %Snakepit.Core.Error{}} =
               Direct.start_link(extra ++ [id: "test", profile: %{}])
    end

    assert %{active: 0} = DynamicSupervisor.count_children(host)
  end
end
