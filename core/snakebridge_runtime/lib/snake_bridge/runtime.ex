defmodule SnakeBridge.Runtime do
  @moduledoc """
  Generated calls submit bounded semantic data. Direct reflection uses `invoke/4`.
  Selection, admission and resource authority belong to the injected executor.
  Calls are attempted once. A lost executor after possible dispatch is unknown.
  Neither a reconnect nor a transport exception authorizes replay.

  This component starts no OTP processes. Random request/attempt identities are
  allocated here at the calling edge, outside the pure Snakepit execution core.
  """
  alias SnakeBridge.{Context, Python}
  alias Snakepit.Core.Settlement

  alias Snakepit.Core.{
    Contract,
    Error,
    Executor,
    Handle,
    Invocation,
    Operation,
    Outcome,
    Request,
    Scope,
    Target,
    Trace,
    Value
  }

  alias Snakepit.Core.Value.Extension

  @doc "Submit one reviewed unary operation through the prepared executor."
  def unary(%Context{} = ctx, ref, arg, mode) do
    operation = %Invocation{ref: ref, input: arg}

    cond do
      mode not in [:copy, :retain] ->
        reject(request(ctx, operation), Error.new(:invalid_result_policy))

      mode == :retain and ctx.result_policy == :strict_copy ->
        reject(request(ctx, operation), Error.new(:invalid_result_policy))

      mode == :retain and is_nil(ctx.scope) ->
        reject(request(ctx, operation), Error.new(:scope_required))

      true ->
        submit(ctx, {:ok, operation})
    end
  end

  def unary(ctx, _, _, _), do: rejection(ctx, Error.new(:invalid_context))

  @doc "Generated positional interface. No native route or implementation supplied by the caller."
  def generated(%Context{result_policy: mode} = ctx, ref, input)
      when mode in [:copy, :strict_copy] and is_list(input),
      do: submit(ctx, {:ok, %Invocation{ref: ref, input: input}})

  def generated(ctx, ref, _),
    do:
      reject(request(ctx, %Invocation{ref: ref, input: nil}), Error.new(:invalid_semantic_input))

  @doc "Preserve omission, ordered keywords and result policy as bounded interface data."
  def generated_python(%Context{result_policy: :ref, scope: nil} = ctx, ref, args, _kwargs)
      when is_list(args),
      do: reject(request(ctx, %Invocation{ref: ref, input: nil}), Error.new(:scope_required))

  def generated_python(%Context{} = ctx, ref, args, kwargs) when is_list(args) do
    case Python.keyword_pairs(kwargs) do
      {:ok, pairs} ->
        input = %{
          "args" => args,
          "kwargs" => pairs,
          "result_policy" => Atom.to_string(ctx.result_policy)
        }

        submit(ctx, {:ok, %Invocation{ref: ref, input: input}})

      {:error, error} ->
        reject(request(ctx, %Invocation{ref: ref, input: nil}), error)
    end
  end

  def generated_python(ctx, ref, _, _),
    do:
      reject(request(ctx, %Invocation{ref: ref, input: nil}), Error.new(:invalid_semantic_input))

  def shared_positional(ctx, ref, args, kwargs) when kwargs in [[], %{}],
    do: generated(ctx, ref, args)

  def shared_positional(ctx, _, _, _), do: rejection(ctx, Error.new(:invalid_semantic_input))

  # Only an explicitly direct profile can execute this operation. Generated
  # identifiers on a caller-provided descriptor are rejected before selection.
  def invoke(%Context{} = context, %{abi: "snakebridge.rust/1"}, _, _),
    do: rejection(context, Error.new(:unsupported_binding_abi), "snakebridge.rust/1")

  def invoke(%Context{result_policy: :ref, scope: nil} = context, %{abi: abi}, _, _),
    do: rejection(context, Error.new(:scope_required), frontend_namespace(abi))

  def invoke(%Context{} = context, %{abi: abi} = descriptor, args, kwargs) do
    controls = %{scoped?: context.scope != nil, result_policy: context.result_policy}

    with false <-
           Enum.any?([:operation_id, :interface_id, :binding_id], &Map.has_key?(descriptor, &1)),
         {:ok, adapter} <- Map.fetch(context.frontends, abi),
         {:ok, %Operation{ref: nil} = op, hard} <-
           adapter.lower(controls, descriptor, args, kwargs),
         {:ok, configured} <- Context.with_requirements(context, hard) do
      submit(configured, {:ok, op})
    else
      :error ->
        rejection(context, Error.new(:unsupported_binding_abi), frontend_namespace(abi))

      {:ok, %Operation{ref: ref}, _} when not is_nil(ref) ->
        rejection(context, Error.new(:unsupported_binding_abi), frontend_namespace(abi))

      {:error, %Error{} = error} ->
        rejection(context, error, frontend_namespace(abi))

      _ ->
        rejection(context, Error.new(:invalid_lowering), frontend_namespace(abi))
    end
  end

  def invoke(context, _, _, _), do: rejection(context, Error.new(:invalid_context))

  def next(context, handle), do: submit(context, Python.cursor_operation(:next, handle))

  def close_cursor(%Context{} = context, handle),
    do: submit(%{context | requirements: nil}, Python.cursor_operation(:close_cursor, handle))

  def close_cursor(context, _),
    do: rejection(context, Error.new(:invalid_context), "snakebridge.python/2")

  def materialize(%Context{} = context, %Handle{} = handle) do
    submit(
      %{context | result_policy: :strict_copy},
      {:ok,
       %Operation{
         namespace: "snakebridge.python/2",
         name: "materialize",
         payload: %{"receiver" => handle, "args" => [], "kwargs" => %{}}
       }}
    )
  end

  def materialize(context, _),
    do: rejection(context, Error.new(:invalid_handle), "snakebridge.python/2")

  def open_scope(%Context{} = context, owner_id) do
    request = %{resource_request(context, :open_scope, %{}) | scope: nil}

    with :ok <- Target.validate(context.target),
         :ok <- Request.validate(request),
         :ok <- Executor.check(context.exports, :resources),
         true <- Contract.id?(owner_id) do
      captured =
        capture(fn ->
          context.executor.open_scope(
            context.target,
            owner_id,
            resource_options(context, request)
          )
        end)

      case captured do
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

  def close_scope(context),
    do: reject(resource_request(context, :close_scope, %{}), Error.new(:scope_required))

  def release(%Context{scope: %Scope{} = scope} = context, %Handle{} = handle) do
    with :ok <- Handle.validate(handle), true <- Handle.valid_for?(handle, scope) do
      resource(context, :release, [scope, [handle]], %{
        "scope" => Scope.to_map(scope),
        "handles" => [Handle.to_map(handle)]
      })
    else
      {:error, error} -> reject(resource_request(context, :release, %{}), error)
      false -> reject(resource_request(context, :release, %{}), Error.new(:stale_handle))
    end
  end

  def release(context, _),
    do: reject(resource_request(context, :release, %{}), Error.new(:scope_required))

  defp submit(%Context{} = context, {:ok, operation}) do
    operation =
      case operation do
        %Operation{namespace: "snakebridge.python/2", name: name} when name != "close_cursor" ->
          %{
            operation
            | payload:
                Map.put(operation.payload, "result_policy", %{
                  "mode" => Atom.to_string(context.result_policy)
                })
          }

        other ->
          other
      end

    request = request(context, operation)

    with :ok <- Request.ingress(request),
         :ok <- Executor.admit_shape(context.exports, request),
         :ok <- handles(Request.input(operation), context.scope) do
      opts = Keyword.put(context.executor_options, :caller, self())
      captured = capture(fn -> context.executor.invoke(context.target, request, opts) end)
      Settlement.resolve(request, captured)
    else
      {:error, error} -> reject(request, error)
    end
  end

  defp submit(context, {:error, %Error{} = error}), do: rejection(context, error)
  defp submit(context, _), do: rejection(context, Error.new(:invalid_context))

  defp resource(context, action, arguments, payload) do
    request = resource_request(%{context | requirements: nil}, action, payload)

    with :ok <- Target.validate(context.target),
         :ok <- Request.validate(request),
         :ok <- Executor.check(context.exports, :resources) do
      captured =
        capture(fn ->
          apply(
            context.executor,
            action,
            [context.target | arguments] ++ [resource_options(context, request)]
          )
        end)

      Settlement.resolve(request, captured)
    else
      {:error, error} -> reject(request, error)
    end
  end

  defp resource_request(context, action, payload),
    do:
      request(context, %Operation{
        namespace: "snakepit.resource",
        name: Atom.to_string(action),
        payload: payload
      })

  defp resource_options(%Context{} = context, request),
    do:
      Keyword.merge(context.executor_options,
        caller: self(),
        request_id: request.request_id,
        attempt_id: request.attempt_id,
        trace: request.trace,
        budget_ms: request.budget_ms,
        requirements: request.requirements
      )

  defp capture(call) do
    {:ok, call.()}
  rescue
    _exception -> {:error, :executor_failed}
  catch
    :exit, _reason -> {:error, :executor_lost}
    :throw, _reason -> {:error, :executor_failed}
  end

  defp scope_result(request, target, owner_id, {:ok, %Scope{} = scope}) do
    target_matches =
      case target.selector do
        {:worker, worker_id} ->
          scope.authority_id == target.authority_id and scope.domain_id == worker_id

        _ ->
          true
      end

    if Scope.validate(scope) == :ok and scope.owner_id == owner_id and target_matches,
      do: {:ok, scope},
      else: scope_unknown(request, :invalid_scope)
  end

  defp scope_result(request, _target, _owner, {:error, %Error{} = error}) do
    if Outcome.validate(Outcome.failed(request, error)) == :ok,
      do: scope_error(request, error),
      else: scope_unknown(request, :invalid_settlement)
  end

  defp scope_result(request, _target, _owner, _), do: scope_unknown(request, :invalid_settlement)

  defp scope_unknown(request, reason),
    do:
      scope_error(
        request,
        Error.new(
          :scope_open_unknown,
          "Scope creation may have completed; no validated scope was observed",
          %{"cause" => Atom.to_string(reason)}
        )
      )

  defp scope_error(request, error) do
    correlation = %{
      "request_id" => request.request_id,
      "attempt_id" => request.attempt_id,
      "trace_id" =>
        if(Contract.id?(request.trace.trace_id), do: request.trace.trace_id, else: nil)
    }

    details =
      if is_map(error.details) and not is_struct(error.details),
        do: Map.merge(error.details, correlation),
        else: Map.put(correlation, "executor_details", error.details)

    # Correlation must remain available even if adding it would exceed the
    # portable value budget of an otherwise valid executor error.
    details =
      if Value.validate(details) == :ok,
        do: details,
        else: Map.put(correlation, "details_omitted", true)

    {:error, %{error | details: details}}
  end

  defp frontend_namespace(2), do: "snakebridge.python/2"
  defp frontend_namespace("snakebridge.rust/1"), do: "snakebridge.rust/1"
  defp frontend_namespace(_), do: "snakebridge.local"

  defp rejection(context, error), do: rejection(context, error, "snakebridge.local")

  defp rejection(context, error, namespace) do
    operation = %Operation{namespace: namespace, name: "invalid", payload: nil}
    reject(request(context, operation), error)
  end

  # Never echo an invalid trace into a portable rejection. Request and
  # attempt identifiers remain those of this undispatched operation.
  defp reject(request, error) do
    if Trace.validate(request.trace) == :ok,
      do: Outcome.rejected(request, error),
      else: Outcome.rejected(%{request | trace: trace(nil)}, error)
  end

  defp request(context, operation) do
    %Request{
      request_id: identifier(),
      attempt_id: identifier(),
      operation: operation,
      budget_ms: if(is_struct(context, Context), do: context.budget_ms, else: 1),
      scope: if(is_struct(context, Context), do: context.scope, else: nil),
      requirements: if(is_struct(context, Context), do: context.requirements, else: nil),
      trace: trace(context)
    }
  end

  defp trace(%Context{trace: %Trace{} = trace}),
    do: Trace.child(trace, Base.encode16(:crypto.strong_rand_bytes(8), case: :lower))

  defp trace(_),
    do: %Trace{
      trace_id: identifier(),
      span_id: :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
    }

  defp identifier, do: :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)

  defp handles(%Handle{} = handle, %Scope{} = scope) do
    if Handle.valid_for?(handle, scope), do: :ok, else: {:error, Error.new(:stale_handle)}
  end

  defp handles(%Handle{}, _), do: {:error, Error.new(:scope_required)}
  defp handles(%Extension{value: value}, scope), do: handles(value, scope)
  defp handles(value, scope) when is_list(value), do: all(value, scope)

  defp handles(value, scope) when is_map(value) and not is_struct(value),
    do: all(Map.values(value), scope)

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
