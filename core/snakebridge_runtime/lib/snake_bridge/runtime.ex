defmodule SnakeBridge.Runtime do
  @moduledoc """
  Generated and dynamic calls meet at `invoke/4`. Python lowering is local;
  selection, admission and resource authority belong to the injected executor.
  Calls are attempted once. A lost executor after possible dispatch is unknown.
  Neither a reconnect nor a transport exception authorizes replay.

  This component starts no OTP processes. Random request/attempt identities are
  allocated here at the calling edge, outside the pure Snakepit execution core.
  """
  alias SnakeBridge.{Context, Python}
  alias Snakepit.Core.{Contract, Error, Executor, Handle, Operation, Outcome, Request, Scope, Target, Trace, Value}
  alias Snakepit.Core.Value.Extension

  def invoke(%Context{} = context, %{abi: abi} = descriptor, args, kwargs) do
    controls = %{scoped?: context.scope != nil, result_policy: context.result_policy}
    with {:ok, adapter} <- Map.fetch(context.frontends, abi),
         {:ok, %Operation{} = op, hard} <- adapter.lower(controls, descriptor, args, kwargs),
         :ok <- same_ref(descriptor, op.ref),
         {:ok, configured} <- Context.with_requirements(context, hard) do
      submit(configured, {:ok, op}) |> validate_result(adapter, descriptor)
    else
      :error -> rejection(context, Error.new(:unsupported_binding_abi))
      {:error, %Error{} = error} -> rejection(context, error)
      _ -> rejection(context, Error.new(:invalid_lowering))
    end
  end
  def invoke(context, _, _, _), do: rejection(context, Error.new(:invalid_context))

  # A frontend can add hard constraints. It cannot substitute a route, target,
  # authority, trace or grant, or silently downgrade a generated call to dynamic.
  defp same_ref(%{operation_id: op, interface_id: iface},
                %{"operation_id" => op, "interface_id" => iface}), do: :ok
  defp same_ref(desc, nil) when not is_map_key(desc, :operation_id) and not is_map_key(desc, :interface_id), do: :ok
  defp same_ref(_, _), do: {:error, Error.new(:operation_ref_mismatch)}

  # Only the runtime owns settlement. A bad result after dispatch is uncertain.
  defp validate_result(%Outcome{status: :completed, error: nil} = result, adapter, descriptor) do
    case capture(fn -> adapter.validate_result(result.value, descriptor) end) do
      {:ok, :ok} -> result
      _ -> %{result | status: :unknown, value: nil, error: Error.new(:invalid_foreign_result)}
    end
  end
  defp validate_result(result, _, _), do: result

  def next(context, handle), do: submit(context, Python.cursor_operation(:next, handle))
  def close_cursor(%Context{} = context, handle), do: submit(%{context | requirements: nil}, Python.cursor_operation(:close_cursor, handle))
  def close_cursor(context, _), do: rejection(context, Error.new(:invalid_context))
  def materialize(%Context{} = context, %Handle{} = handle) do
    submit(%{context | result_policy: :strict_copy}, {:ok, %Operation{namespace: "snakebridge.python/2", name: "materialize",
      payload: %{"receiver" => handle, "args" => [], "kwargs" => %{}}}})
  end
  def materialize(context, _), do: rejection(context, Error.new(:invalid_handle))

  def open_scope(%Context{} = context, owner_id) do
    request = %{resource_request(context, :open_scope, %{}) | scope: nil}
    with :ok <- Target.validate(context.target),
         :ok <- Request.validate(request),
         :ok <- Executor.check(context.executor.module_info(:exports), :resources),
         true <- Contract.id?(owner_id) do
      case capture(fn -> context.executor.open_scope(context.target, owner_id, resource_options(context, request)) end) do
        {:ok, result} -> scope_result(request, context.target, owner_id, result)
        {:error, reason} -> scope_unknown(request, reason)
      end
    else
      {:error, error} -> scope_error(request, error)
      false -> scope_error(request, Error.new(:invalid_owner))
    end
  end
  def open_scope(context, _) do
    scope_error(resource_request(context, :open_scope, %{}), Error.new(:invalid_context))
  end

  def close_scope(%Context{scope: %Scope{} = scope} = context) do
    resource(context, :close_scope, [scope], %{"scope" => Scope.to_map(scope)})
  end
  def close_scope(context), do: rejection(context, Error.new(:scope_required))

  def release(%Context{scope: %Scope{} = scope} = context, %Handle{} = handle) do
    with :ok <- Handle.validate(handle), true <- Handle.valid_for?(handle, scope) do
      resource(context, :release, [scope, [handle]],
        %{"scope" => Scope.to_map(scope), "handles" => [Handle.to_map(handle)]})
    else
      {:error, error} -> rejection(context, error)
      false -> rejection(context, Error.new(:stale_handle))
    end
  end
  def release(context, _), do: rejection(context, Error.new(:scope_required))

  defp submit(%Context{} = context, {:ok, %Operation{} = operation}) do
    operation = if operation.namespace != "snakebridge.python/2" or operation.name == "close_cursor", do: operation,
      else: %{operation | payload: Map.put(operation.payload, "result_policy", %{"mode" => Atom.to_string(context.result_policy)})}
    request = request(context, operation)

    with :ok <- Request.validate(request),
         :ok <- if(context.scope != nil or context.result_policy == :ref,
                   do: Executor.check(context.executor.module_info(:exports), :resources), else: :ok),
         :ok <- handles(operation.payload, context.scope) do
      settle(request, fn -> context.executor.invoke(context.target, request, Keyword.put(context.executor_options, :caller, self())) end)
    else
      {:error, error} -> Outcome.rejected(request, error)
    end
  end
  defp submit(context, {:error, %Error{} = error}), do: rejection(context, error)
  defp submit(context, _), do: rejection(context, Error.new(:invalid_context))

  defp resource(context, action, arguments, payload) do
    request = resource_request(%{context | requirements: nil}, action, payload)
    with :ok <- Target.validate(context.target), :ok <- Request.validate(request),
         :ok <- Executor.check(context.executor.module_info(:exports), :resources) do
      settle(request, fn ->
        apply(context.executor, action, [context.target | arguments] ++ [resource_options(context, request)])
      end)
    else
      {:error, error} -> Outcome.rejected(request, error)
    end
  end

  defp resource_request(context, action, payload),
    do: request(context, %Operation{namespace: "snakepit.resource", name: Atom.to_string(action), payload: payload})

  defp resource_options(%Context{} = context, request), do: Keyword.merge(context.executor_options,
    [caller: self(), request_id: request.request_id, attempt_id: request.attempt_id, trace: request.trace,
      budget_ms: request.budget_ms, requirements: request.requirements])

  defp settle(request, call) do
    case capture(call) do
      {:ok, outcome} ->
        if Outcome.valid_for?(outcome, request), do: outcome,
          else: Outcome.unknown(request, Error.new(:invalid_settlement))
      {:error, reason} -> Outcome.unknown(request, Error.new(reason))
    end
  end

  defp capture(call) do
    {:ok, call.()}
  rescue
    _exception -> {:error, :executor_failed}
  catch
    :exit, _reason -> {:error, :executor_lost}
    :throw, _reason -> {:error, :executor_failed}
  end

  defp scope_result(request, target, owner_id, {:ok, %Scope{} = scope}) do
    target_matches = case target.selector do
      {:worker, worker_id} -> scope.authority_id == target.authority_id and scope.domain_id == worker_id
      _ -> true
    end
    if Scope.validate(scope) == :ok and scope.owner_id == owner_id and target_matches,
      do: {:ok, scope}, else: scope_unknown(request, :invalid_scope)
  end
  defp scope_result(request, _target, _owner, {:error, %Error{} = error}) do
    if Outcome.validate(Outcome.failed(request, error)) == :ok,
      do: scope_error(request, error), else: scope_unknown(request, :invalid_settlement)
  end
  defp scope_result(request, _target, _owner, _), do: scope_unknown(request, :invalid_settlement)

  defp scope_unknown(request, reason), do: scope_error(request,
    Error.new(:scope_open_unknown, "Scope creation may have completed; no validated scope was observed",
      %{"cause" => Atom.to_string(reason)}))

  defp scope_error(request, error) do
    correlation = %{"request_id" => request.request_id, "attempt_id" => request.attempt_id,
      "trace_id" => if(Contract.id?(request.trace.trace_id), do: request.trace.trace_id, else: nil)}
    details = if is_map(error.details) and not is_struct(error.details),
      do: Map.merge(error.details, correlation), else: Map.put(correlation, "executor_details", error.details)
    # Correlation must remain available even if adding it would exceed the
    # portable value budget of an otherwise valid executor error.
    details = if Value.validate(details) == :ok, do: details, else: Map.put(correlation, "details_omitted", true)
    {:error, %{error | details: details}}
  end

  defp rejection(context, error), do: rejection(context, error, "snakebridge.python/2")
  defp rejection(context, error, namespace) do
    operation = %Operation{namespace: namespace, name: "invalid", payload: nil}
    Outcome.rejected(request(context, operation), error)
  end

  defp request(context, operation) do
    %Request{request_id: identifier(), attempt_id: identifier(), operation: operation,
             budget_ms: if(is_struct(context, Context), do: context.budget_ms, else: 1),
             scope: if(is_struct(context, Context), do: context.scope, else: nil),
             requirements: if(is_struct(context, Context), do: context.requirements, else: nil),
             trace: trace(context)}
  end

  defp trace(%Context{trace: %Trace{} = trace}),
    do: Trace.child(trace, Base.encode16(:crypto.strong_rand_bytes(8), case: :lower))
  defp trace(_), do: %Trace{trace_id: identifier(), span_id: :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}
  defp identifier, do: :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

  defp handles(%Handle{} = handle, %Scope{} = scope) do
    if Handle.valid_for?(handle, scope), do: :ok, else: {:error, Error.new(:stale_handle)}
  end
  defp handles(%Handle{}, _), do: {:error, Error.new(:scope_required)}
  defp handles(%Extension{value: value}, scope), do: handles(value, scope)
  defp handles(value, scope) when is_list(value), do: all(value, scope)
  defp handles(value, scope) when is_map(value) and not is_struct(value), do: all(Map.values(value), scope)
  defp handles(_, _), do: :ok

  defp all(values, scope) do
    Enum.reduce_while(values, :ok, fn value, :ok ->
      case handles(value, scope) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end
