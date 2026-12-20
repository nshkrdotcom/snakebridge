defmodule SnakeBridge do
  @moduledoc """
  Python integration composition. The host application starts Snakepit explicitly.
  This application starts no pool, Python interpreter or registry at boot.

  The default executor is the welded Snakepit composition. Source consumers using
  this default include the Snakepit composition in their own dependency graph.
  Runtime-only consumers supply another core-compatible executor directly.
  """
  alias SnakeBridge.{Context, Runtime}

  def context(target, opts \\ [])
  def context(%Snakepit.Core.Target{} = target, opts) when is_list(opts) do
    if Keyword.keyword?(opts) do
      {node, controls} = Keyword.pop(opts, :node, target.node)
      Context.new(%{target | node: node}, Keyword.put_new(controls, :executor, Snakepit.Executor))
    else
      {:error, Snakepit.Core.Error.new(:invalid_context)}
    end
  end
  def context(_, _), do: {:error, Snakepit.Core.Error.new(:invalid_context)}

  def call(context, module, member, args \\ [], kwargs \\ %{}) do
    Runtime.invoke(context, %{abi: 2, kind: :call, module: module, path: path(member)}, args, kwargs)
  end

  @doc "Submit a copied-value Python call to a local durable worker."
  def submit(store, key, release_id, module, member, args, kwargs, budget_ms, parent \\ nil) do
    descriptor = %{kind: :call, module: module, path: path(member)}
    with {:ok, operation} <- SnakeBridge.Python.lower(descriptor, args, kwargs) do
      payload = Map.put(operation.payload, "result_policy", %{"mode" => "strict_copy"})
      params = [store, key, release_id, %{operation | payload: payload}, budget_ms]
      case parent do
        nil -> apply(Snakepit, :submit, params)
        %Snakepit.Core.Trace{} ->
          span = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
          apply(Snakepit, :submit, params ++ [Snakepit.Core.Trace.child(parent, span)])
        _ -> {:error, :invalid_trace}
      end
    end
  end

  def construct(context, module, member, args \\ [], kwargs \\ %{}) do
    Runtime.invoke(context, %{abi: 2, kind: :construct, module: module, path: path(member)}, args, kwargs)
  end

  def get(context, module, member),
    do: Runtime.invoke(context, %{abi: 2, kind: :get, module: module, path: path(member)}, [], %{})

  def method(context, receiver, member, args \\ [], kwargs \\ %{}),
    do: Runtime.invoke(context, %{abi: 2, kind: :method, receiver: receiver, path: path(member)}, args, kwargs)

  def attr(context, receiver, member),
    do: Runtime.invoke(context, %{abi: 2, kind: :attr, receiver: receiver, path: path(member)}, [], %{})

  def set_attr(context, receiver, member, value),
    do: Runtime.invoke(context, %{abi: 2, kind: :set_attr, receiver: receiver, path: path(member)}, [value], %{})

  defdelegate open_scope(context, owner_id), to: Runtime
  defdelegate close_scope(context), to: Runtime
  defdelegate release(context, handle), to: Runtime
  defdelegate materialize(context, handle), to: Runtime
  defdelegate next(context, handle), to: Runtime
  defdelegate close_cursor(context, handle), to: Runtime

  defp path(member) when is_binary(member), do: [member]
  defp path(members), do: members
end
