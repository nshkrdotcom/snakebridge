defmodule SnakeBridge.Direct do
  @moduledoc "Start and stop one independent linked guest per client."
  alias Snakepit.Core.{Definition, Catalog, Error}

  def child_spec(opts),
    do: %{
      id: Keyword.get_lazy(opts, :id, &make_ref/0),
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }

  def start_link(opts) do
    with true <-
           Keyword.keyword?(opts) and
             Enum.sort(Keyword.keys(opts)) in [[:profile], [:id, :profile]],
         opts <-
           Keyword.put_new_lazy(opts, :id, fn ->
             Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
           end),
         id when is_binary(id) and byte_size(id) in 1..128 <- opts[:id],
         true <- String.valid?(id),
         {:ok, entries, exe, argv, deployment} <- SnakeBridge.Launch.resolve(opts[:profile]) do
      digest = opts[:profile].digest

      defs =
        Enum.map(entries, fn e ->
          %Definition{
            ref: e["ref"],
            binding_id: e["binding_id"],
            adapter: SnakeBridge.Linked,
            spec: e
          }
        end)

      with {:ok, catalog} <- Catalog.new(digest, opts[:id], defs) do
        Snakepit.Direct.start_link(%{
          id: opts[:id],
          exe: exe,
          argv: argv,
          catalog: catalog,
          digest: deployment,
          release: digest
        })
      end
    else
      _ -> {:error, Error.new(:invalid_deployment)}
    end
  end

  defdelegate await_ready(pid, timeout), to: Snakepit.Direct

  def context(pid, opts \\ []) do
    with {:ok, target, executor, options} <- Snakepit.Direct.context(pid) do
      SnakeBridge.Context.new(target, [executor: executor, executor_options: options] ++ opts)
    end
  end

  defdelegate stop(pid), to: Snakepit.Direct
end
