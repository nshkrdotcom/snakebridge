defmodule SnakeBridge.Context do
  @moduledoc """
  Caller-owned invocation controls. Supply the same local deadline to each
  operation that shares a budget. Scope ownership remains with Snakepit.
  A local monotonic timestamp cannot be reused on another node.
  """
  @enforce_keys [:server, :deadline_ms]
  defstruct [:server, :scope, :deadline_ms]

  @type t :: %__MODULE__{
          server: GenServer.server(),
          scope: nil | Snakepit.Contract.Scope.t(),
          deadline_ms: integer()
        }

  def new(server, timeout_ms, scope \\ nil)
      when is_integer(timeout_ms) and timeout_ms > 0 do
    %__MODULE__{server: server, scope: scope, deadline_ms: Snakepit.monotonic_ms() + timeout_ms}
  end
end

defmodule SnakeBridge do
  @moduledoc """
  Stateless foreign-function facade. Python calls and generated wrappers use
  the same versioned operation and one Snakepit submission. A completed failure,
  definite rejection and unknown completion remain distinguishable in Outcome.
  No session is implicitly opened, retried, shared or migrated.
  """
  alias SnakeBridge.{Context, Python}
  alias Snakepit.Contract.{Error, Operation, Outcome, Request}

  def call(context, module, name, args \\ [], kwargs \\ %{}),
    do: run(context, :call, [module, name], args, kwargs)

  def construct(context, module, name, args \\ [], kwargs \\ %{}),
    do: run(context, :construct, [module, name], args, kwargs)

  def get(context, module, name), do: run(context, :get, [module, name], [], %{})

  def method(context, handle, name, args \\ [], kwargs \\ %{}),
    do: run(context, :method, [handle, name], args, kwargs)

  def attr(context, handle, name), do: run(context, :attr, [handle, name], [], %{})

  def set_attr(context, handle, name, value),
    do: run(context, :set_attr, [handle, name], [value], %{})

  def release(context, handle), do: run(context, :release, handle, [], %{})
  def next(context, cursor), do: run(context, :next, cursor, [], %{})
  def close_cursor(context, cursor), do: run(context, :close_cursor, cursor, [], %{})

  defp run(context, opcode, target, args, kwargs) do
    invoke(context, Python.lower(opcode, target, args, kwargs))
  end

  @doc "Submit exactly once. Local lowering failures never allocate a request."
  def invoke(context, {:ok, %Operation{} = operation}), do: invoke(context, operation)

  def invoke(_context, {:error, %Error{} = error}),
    do: %Outcome{status: :rejected, error: error}

  def invoke(%Context{} = context, %Operation{} = operation) do
    request = %Request{
      id: :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower),
      operation: operation,
      scope: context.scope,
      deadline_ms: context.deadline_ms,
      bytes: 0
    }

    Snakepit.submit(context.server, request)
  end

  def invoke(_context, _operation), do: Outcome.failure(:rejected, :invalid_request)
end
