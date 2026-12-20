defmodule SnakeBridge.Direct do
  @moduledoc """
  Independently supervised clients. The caller owns the DynamicSupervisor.
  Each connect returns a distinct instance and a pinned context. Stop via the
  same supervisor. A pooled client supplies its own Context instead.
  """
  alias Snakepit.Core.{Deployment, Error}
  alias Snakepit.Worker.Instance
  alias SnakeBridge.Context

  def plan(language, opts) when language in [:rust, :python] do
    transport = Keyword.get(opts, :transport, if(language == :rust, do: :socket, else: :grpc))
    if transport == :nif and language != :rust do
      {:error, Error.new(:unsupported_language)}
    else
      Deployment.plan(id: opts[:id], authority: Keyword.get(opts, :authority, "local"),
                      transport: transport, custody: Keyword.get(opts, :custody, :sub_direct))
    end
  end

  def connect(supervisor, language, opts) do
    opts = Keyword.put_new_lazy(opts, :id, fn -> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) end)
    opts = Keyword.put(opts, :language, language)
    opts = if opts[:transport] == :nif, do: Keyword.put_new(opts, :backend, SnakeBridge.Rust.NIF), else: opts
    with {:ok, plan} <- plan(language, opts),
         {:ok, pid} <- DynamicSupervisor.start_child(supervisor, {Instance, {plan, opts}}) do
      result = with {:ok, target, pinned} <- Instance.pin(plan, pid, opts) do
        Context.new(target, Keyword.merge(Keyword.get(opts, :context, []), pinned))
      end
      case result do
        {:ok, context} -> {:ok, %{instance: pid, context: context}}
        error ->
          DynamicSupervisor.terminate_child(supervisor, pid)
          error
      end
    end
  end

  def stop(supervisor, %{instance: pid}), do: DynamicSupervisor.terminate_child(supervisor, pid)
end
