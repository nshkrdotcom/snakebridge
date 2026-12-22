defmodule SnakeBridge.Direct do
  @moduledoc "Start and stop one linked or Independent guest per client."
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
             Enum.sort(Keyword.keys(opts)) in [
               [:custody, :profile],
               [:custody, :id, :profile]
             ],
         opts <-
           Keyword.put_new_lazy(opts, :id, fn ->
             Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
           end),
         %{provider: provider} when is_atom(provider) and not is_nil(provider) <- opts[:custody],
         id when is_binary(id) and byte_size(id) in 1..128 <- opts[:id],
         true <- String.valid?(id),
         {:ok, entries, exe, env, argv, deployment} <- resolve(opts[:profile], opts[:custody]) do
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
        Snakepit.Direct.start_link(
          %{
            id: opts[:id],
            exe: exe,
            env: env,
            argv: argv,
            catalog: catalog,
            digest: deployment,
            release: digest
          },
          opts[:custody]
        )
      end
    else
      _ -> {:error, Error.new(:invalid_deployment)}
    end
  end

  defp resolve(profile, %{client: %{route: route}}) when is_map(route),
    do: SnakeBridge.Launch.remote(profile)

  defp resolve(profile, _), do: SnakeBridge.Launch.resolve(profile)

  defdelegate member(pid), to: Snakepit.Worker.Stdio
  defdelegate reclaim(custody), to: Snakepit.Direct
  defdelegate await_ready(pid, timeout), to: Snakepit.Direct

  def context(pid, opts \\ []) do
    with {:ok, target, executor, options} <- Snakepit.Direct.context(pid) do
      SnakeBridge.Context.new(target, [executor: executor, executor_options: options] ++ opts)
    end
  end

  defdelegate stop(pid), to: Snakepit.Direct
end
