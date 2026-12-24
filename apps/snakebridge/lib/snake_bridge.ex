defmodule SnakeBridge do
  @moduledoc """
  Full composition with an injectable operation executor. Start Snakepit.Runtime for registered clients.
  This application starts no pool, Python interpreter or registry at boot.

  Supply the selected executor explicitly. A pinned client needs no registry.
  """
  alias SnakeBridge.{Context, Runtime}

  @doc "Start a single Direct client when pooling is explicitly disabled."
  def start_link(opts) do
    if Keyword.keyword?(opts) and
         length(Keyword.keys(opts)) == length(Enum.uniq(Keyword.keys(opts))) do
      case Keyword.pop(opts, :pool) do
        {false, direct} -> SnakeBridge.Direct.start_link(direct)
        _ -> {:error, Snakepit.Core.Error.new(:unsupported_profile)}
      end
    else
      {:error, Snakepit.Core.Error.new(:invalid_profile)}
    end
  end

  defdelegate await_ready(pid, timeout), to: SnakeBridge.Direct
  defdelegate stop(pid), to: SnakeBridge.Direct

  def context(target, opts \\ [])
  def context(pid, opts) when is_pid(pid), do: SnakeBridge.Direct.context(pid, opts)

  def context(%Snakepit.Core.Target{} = target, opts) when is_list(opts) do
    if Keyword.keyword?(opts) do
      {node, controls} = Keyword.pop(opts, :node, target.node)
      Context.new(%{target | node: node}, controls)
    else
      {:error, Snakepit.Core.Error.new(:invalid_context)}
    end
  end

  def context(_, _), do: {:error, Snakepit.Core.Error.new(:invalid_context)}

  def call(context, module, member, args \\ [], kwargs \\ %{}) do
    Runtime.invoke(
      context,
      %{abi: 2, kind: :call, module: module, path: path(member)},
      args,
      kwargs
    )
  end

  def construct(context, module, member, args \\ [], kwargs \\ %{}) do
    Runtime.invoke(
      context,
      %{abi: 2, kind: :construct, module: module, path: path(member)},
      args,
      kwargs
    )
  end

  def get(context, module, member),
    do:
      Runtime.invoke(context, %{abi: 2, kind: :get, module: module, path: path(member)}, [], %{})

  def method(context, receiver, member, args \\ [], kwargs \\ %{}),
    do:
      Runtime.invoke(
        context,
        %{abi: 2, kind: :method, receiver: receiver, path: path(member)},
        args,
        kwargs
      )

  def attr(context, receiver, member),
    do:
      Runtime.invoke(
        context,
        %{abi: 2, kind: :attr, receiver: receiver, path: path(member)},
        [],
        %{}
      )

  def set_attr(context, receiver, member, value),
    do:
      Runtime.invoke(
        context,
        %{abi: 2, kind: :set_attr, receiver: receiver, path: path(member)},
        [value],
        %{}
      )

  defdelegate open_scope(context, owner_id), to: Runtime
  defdelegate close_scope(context), to: Runtime
  defdelegate release(context, handle), to: Runtime
  defdelegate materialize(context, handle), to: Runtime
  defdelegate next(context, handle), to: Runtime
  defdelegate close_cursor(context, handle), to: Runtime

  defp path(member) when is_binary(member), do: [member]
  defp path(members), do: members
end
