defmodule SnakeBridge.RuntimeFixture.DirectSelector do
  @moduledoc """
  Test composition selecting one explicit endpoint without admission or queue
  state. It proves that replacing the target implementation does not replace
  bindings, workers or transport. It is not another instance of Snakepit.Pool.
  """
  use GenServer
  @behaviour Snakepit.Core.Service

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))

  @impl true
  def init(opts) do
    [target] = Keyword.fetch!(opts, :workers)
    {:ok, {Keyword.fetch!(opts, :executor), target}}
  end

  @impl true
  def handle_call(:configuration, _, state), do: {:reply, state, state}

  @impl Snakepit.Core.Service
  def invoke(server, request, opts) do
    {executor, target} = GenServer.call(server, :configuration)
    executor.invoke(target, request, opts)
  end

  @impl Snakepit.Core.Service
  def open_scope(server, owner, opts) do
    {executor, target} = GenServer.call(server, :configuration)
    executor.open_scope(target, owner, opts)
  end

  @impl Snakepit.Core.Service
  def close_scope(server, scope, opts) do
    {executor, target} = GenServer.call(server, :configuration)
    executor.close_scope(target, scope, opts)
  end

  @impl Snakepit.Core.Service
  def release(server, scope, handles, opts) do
    {executor, target} = GenServer.call(server, :configuration)
    executor.release(target, scope, handles, opts)
  end
end
