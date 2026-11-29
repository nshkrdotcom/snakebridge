defmodule SnakeBridge.Context do
  @moduledoc """
  Explicit invocation controls. A target is portable identity; its executor is
  trusted local composition. No server address or absolute monotonic timestamp
  forms part of this context. Each invocation receives a fresh bounded budget.

  A scope is optional for copied values and required for live Python objects.
  Passing this struct to another PID does not transfer ownership of its scope.
  """
  alias Snakepit.Core.{Error, Scope, Target, Trace}

  @enforce_keys [:target, :executor, :budget_ms]
  defstruct [:target, :executor, :budget_ms, :scope, :trace]
  @type t :: %__MODULE__{
          target: Target.t(), executor: module(), budget_ms: pos_integer(),
          scope: nil | Scope.t(), trace: nil | Trace.t()
        }

  def new(%Target{} = target, opts) when is_list(opts) do
    if Keyword.keyword?(opts) and Enum.all?(Keyword.keys(opts), &(&1 in [:executor, :budget_ms, :scope, :trace])) do
      build(target, opts)
    else
      {:error, Error.new(:invalid_context, "Use explicit executor, budget_ms, scope and trace controls")}
    end
  end
  def new(_, _), do: {:error, Error.new(:invalid_context)}

  defp build(target, opts) do
    executor = Keyword.get(opts, :executor)
    budget = Keyword.get(opts, :budget_ms, 30_000)
    scope = Keyword.get(opts, :scope)
    trace = Keyword.get(opts, :trace) || %Trace{trace_id: identifier(16), span_id: identifier(8)}

    with :ok <- Target.validate(target),
         :ok <- validate_executor(executor),
         true <- is_integer(budget) and budget in 1..86_400_000,
         :ok <- validate_optional(scope, Scope),
         :ok <- validate_optional(trace, Trace),
         true <- scope_target?(scope, target) do
      {:ok, %__MODULE__{target: target, executor: executor, budget_ms: budget, scope: scope, trace: trace}}
    else
      {:error, _} = error -> error
      _ -> {:error, Error.new(:invalid_context)}
    end
  end

  def with_scope(%__MODULE__{} = context, %Scope{} = scope) do
    new(context.target, executor: context.executor, budget_ms: context.budget_ms,
        scope: scope, trace: context.trace)
  end

  defp validate_optional(nil, _module), do: :ok
  defp validate_optional(value, module), do: module.validate(value)
  defp scope_target?(nil, _target), do: true
  defp scope_target?(scope, %Target{authority_id: authority, selector: {:worker, worker}}),
    do: scope.authority_id == authority and scope.worker_id == worker
  # Pool/custom target authority owns selection; the scope belongs to the
  # chosen endpoint. Membership and routing remain the executor's decision.
  defp scope_target?(%Scope{}, %Target{}), do: true
  defp validate_executor(module) when is_atom(module) and module not in [nil, true, false] do
    # Runtime is an effect boundary. Load only the explicitly configured local
    # port; this is not discovery and does not select any fallback executor.
    case Code.ensure_loaded(module) do
      {:module, ^module} ->
        required = [invoke: 3, open_scope: 3, close_scope: 3, release: 4]
        if Enum.all?(required, fn {name, arity} -> function_exported?(module, name, arity) end),
          do: :ok, else: {:error, Error.new(:invalid_executor, "Configured executor does not implement the Core executor port")}
      {:error, _} ->
        {:error, Error.new(:executor_unavailable, "Include the configured executor application or inject an available Core executor")}
    end
  end
  defp validate_executor(_), do: {:error, Error.new(:invalid_executor, "An explicit executor module is required")}
  defp identifier(bytes), do: :crypto.strong_rand_bytes(bytes) |> Base.encode16(case: :lower)
end
