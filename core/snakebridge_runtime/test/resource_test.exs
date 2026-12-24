defmodule SnakeBridge.ResourceTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.{Context, Runtime}
  alias Snakepit.Core.{Error, Handle, Operation, Outcome, Request, Scope, Target, Trace}

  defmodule Executor do
    @behaviour Snakepit.Core.Executor
    def invoke(_target, _request, _opts), do: raise("unused")
    def close_scope(target, scope, opts), do: control(target, :close_scope, scope, opts)
    def release(target, scope, _handles, opts), do: control(target, :release, scope, opts)

    def open_scope(target, owner, opts) do
      send(Keyword.fetch!(opts, :caller), {:resource_call, :open_scope, opts})

      case elem(target.selector, 1) do
        "raise" ->
          raise "executor failed after submission"

        "wrong-owner" ->
          {:ok, scope(target, "another-owner")}

        "wrong-worker" ->
          {:ok, %{scope(target, owner) | domain_id: "another-worker"}}

        "cross-authority" ->
          {:ok, %{scope(target, owner) | authority_id: "worker-host", domain_id: "python"}}

        "known-error" ->
          {:error,
           Error.new(:target_unavailable, "", %{"request_id" => "foreign", "cause" => "offline"})}

        _ ->
          {:ok, scope(target, owner)}
      end
    end

    def scope(target, owner) do
      %Scope{
        authority_id: target.authority_id,
        authority_epoch: "epoch",
        domain_id: elem(target.selector, 1),
        domain_epoch: "incarnation",
        id: "scope",
        owner_id: owner
      }
    end

    defp control(target, action, scope, opts) do
      send(Keyword.fetch!(opts, :caller), {:resource_call, action, opts})

      request = %Request{
        request_id: Keyword.fetch!(opts, :request_id),
        attempt_id: Keyword.fetch!(opts, :attempt_id),
        trace: Keyword.fetch!(opts, :trace),
        budget_ms: Keyword.fetch!(opts, :budget_ms),
        scope: scope,
        operation: %Operation{
          namespace: "snakepit.resource",
          name: Atom.to_string(action),
          payload: %{}
        }
      }

      case elem(target.selector, 1) do
        "raise" ->
          raise "executor failed after submission"

        "exit" ->
          exit(:executor_disappeared)

        "bad-identity" ->
          %{Outcome.completed(request, nil) | attempt_id: "foreign-attempt"}

        "bad-trace" ->
          %{Outcome.completed(request, nil) | trace: %{request.trace | span_id: "foreign-span"}}

        _ ->
          Outcome.completed(request, nil)
      end
    end
  end

  defp context(worker) do
    target = %Target{authority_id: "authority", selector: {:worker, worker}}

    trace = %Trace{
      trace_id: "resource-trace",
      span_id: "resource-span",
      metadata: %{"correlation_id" => "resource-origin"}
    }

    {:ok, context} =
      Context.new(target,
        executor: Executor,
        scope: Executor.scope(target, "owner"),
        trace: trace,
        budget_ms: 1000
      )

    context
  end

  defp handle(scope) do
    %Handle{
      authority_id: scope.authority_id,
      authority_epoch: scope.authority_epoch,
      domain_id: scope.domain_id,
      domain_epoch: scope.domain_epoch,
      scope_id: scope.id,
      scope_generation: scope.generation,
      owner_id: scope.owner_id,
      id: "handle",
      kind: "object"
    }
  end

  test "quarantine permits a valid copy but withholds nested live references" do
    ctx = context("worker")

    receipt = %Outcome{
      status: :completed,
      request_id: "call",
      attempt_id: "attempt",
      trace: ctx.trace,
      result_validity: :valid,
      resource_safety: :quarantine,
      value: nil
    }

    assert {:ok, nil} = SnakeBridge.Result.project(receipt)

    assert {:error, %SnakeBridge.Error{kind: :resource_unavailable, request_id: "call"}} =
             SnakeBridge.Result.project(%{receipt | value: [%{"item" => handle(ctx.scope)}]})
  end

  defp control(:close_scope, context), do: Runtime.close_scope(context)
  defp control(:release, context), do: Runtime.release(context, handle(context.scope))

  test "resource controls allocate one identity and preserve complete caller trace through settlement" do
    context = context("valid")

    outcomes =
      for action <- [:close_scope, :release] do
        outcome = control(action, context)
        assert_receive {:resource_call, ^action, opts}
        assert %Outcome{status: :completed, error: nil} = outcome
        assert outcome.request_id == opts[:request_id]
        assert outcome.attempt_id == opts[:attempt_id]
        assert outcome.trace == opts[:trace]
        assert outcome.trace.trace_id == context.trace.trace_id
        assert outcome.trace.parent_span_id == context.trace.span_id
        refute opts[:trace].span_id == context.trace.span_id
        assert opts[:caller] == self()
        assert opts[:budget_ms] == 1000
        outcome
      end

    [closed, released] = outcomes
    refute closed.request_id == released.request_id
    refute closed.attempt_id == released.attempt_id
  end

  test "resource executor exceptions and invalid settlements remain unknown under the original identity" do
    for {action, worker, code} <- [
          {:close_scope, "raise", :executor_failed},
          {:release, "exit", :executor_lost},
          {:close_scope, "bad-identity", :invalid_settlement},
          {:release, "bad-trace", :invalid_settlement}
        ] do
      context = context(worker)

      assert %Outcome{status: :unknown, error: %Error{code: ^code}} =
               outcome = control(action, context)

      assert_receive {:resource_call, ^action, opts}
      assert outcome.request_id == opts[:request_id]
      assert outcome.attempt_id == opts[:attempt_id]
      assert outcome.trace == opts[:trace]
      assert outcome.trace.trace_id == context.trace.trace_id
      assert outcome.trace.parent_span_id == context.trace.span_id
    end
  end

  test "scope creation validates owner and worker and correlates uncertain and known errors" do
    for worker <- ["raise", "wrong-owner", "wrong-worker", "known-error"] do
      context = context(worker)
      assert {:error, %Error{} = error} = Runtime.open_scope(context, "owner")
      assert_receive {:resource_call, :open_scope, opts}

      assert error.code ==
               if(worker == "known-error", do: :target_unavailable, else: :scope_open_unknown)

      assert error.details["request_id"] == opts[:request_id]
      assert error.details["attempt_id"] == opts[:attempt_id]
      assert error.details["trace_id"] == context.trace.trace_id
      refute opts[:trace].span_id == context.trace.span_id
      assert opts[:caller] == self()
      if worker == "known-error", do: assert(error.details["cause"] == "offline")
    end

    context = context("valid")
    assert {:ok, scope} = Runtime.open_scope(context, "owner")
    assert scope == context.scope
  end

  test "selector authority may differ from the endpoint authority owning a pool or custom scope" do
    for selector <- [{:pool, "cross-authority"}, {"custom", "cross-authority"}] do
      target = %Target{authority_id: "scheduler", selector: selector}
      assert {:ok, context} = Context.new(target, executor: Executor)

      assert {:ok, %Scope{authority_id: "worker-host", domain_id: "python"} = scope} =
               Runtime.open_scope(context, "owner")

      assert {:ok, scoped} = Context.with_scope(context, scope)
      assert scoped.target == target
      assert scoped.scope == scope

      direct = %Target{authority_id: "scheduler", selector: {:worker, "python"}}

      assert {:error, %Error{code: :invalid_context}} =
               Context.new(direct, executor: Executor, scope: scope)

      wrong_worker = %Target{authority_id: "worker-host", selector: {:worker, "another-worker"}}

      assert {:error, %Error{code: :invalid_context}} =
               Context.new(wrong_worker, executor: Executor, scope: scope)
    end
  end
end
