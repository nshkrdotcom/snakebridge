defmodule SnakeBridge.Direct do
  @moduledoc "Start and stop one linked or Independent guest per client."
  alias Snakepit.Core.{Catalog, Definition, Error}

  def child_spec(opts),
    do: %{
      id:
        if(Keyword.keyword?(opts), do: Keyword.get_lazy(opts, :id, &make_ref/0), else: make_ref()),
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }

  def start_link(opts) do
    with :ok <- options(opts),
         id =
           Keyword.get_lazy(opts, :id, fn ->
             Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
           end),
         :ok <- identifier(id),
         :ok <- provider(opts[:custody]),
         {:ok, resolved} <- SnakeBridge.Launch.resolve(opts[:profile]),
         :ok <-
           custody_binding(
             opts[:profile].binding,
             opts[:custody],
             Keyword.get(opts, :channel, :stdio)
           ) do
      definitions =
        Enum.map(resolved.entries, fn entry ->
          %Definition{
            ref: entry["ref"],
            binding_id: entry["binding_id"],
            adapter: SnakeBridge.Linked,
            result:
              if(SnakeBridge.Linked.returns_handle?(entry["output"]), do: :handle, else: :copy),
            consumes: SnakeBridge.Linked.handle_slots(entry["parameters"], "consume"),
            mutates: SnakeBridge.Linked.handle_slots(entry["parameters"], "borrow_mut"),
            spec: entry
          }
        end)

      with {:ok, catalog} <- Catalog.new(resolved.release, id, definitions) do
        Snakepit.Direct.start_link(
          %{
            id: id,
            channel: Keyword.get(opts, :channel, :stdio),
            exe: resolved.executable,
            env: resolved.env,
            argv: resolved.argv,
            catalog: catalog,
            digest: resolved.deployment,
            release: resolved.release
          },
          opts[:custody]
        )
      end
    end
  end

  defp options(opts) do
    if Keyword.keyword?(opts) and
         Enum.sort(Keyword.keys(opts)) in [
           [:channel, :custody, :id, :profile],
           [:channel, :custody, :profile],
           [:custody, :id, :profile],
           [:custody, :profile]
         ], do: :ok, else: {:error, Error.new(:invalid_profile)}
  end

  defp identifier(id) do
    if is_binary(id) and byte_size(id) in 1..256 and String.valid?(id),
      do: :ok,
      else: {:error, Error.new(:invalid_profile)}
  end

  defp provider(%{provider: module}) when is_atom(module) and not is_nil(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :launch, 2),
      do: :ok,
      else: {:error, Error.new(:invalid_custody)}
  end

  defp provider(_), do: {:error, Error.new(:invalid_custody)}

  defp custody_binding({:local, _}, custody, _channel) do
    case custody do
      %{client: %{route: route}} when route != :local -> {:error, Error.new(:invalid_custody)}
      _ -> :ok
    end
  end

  defp custody_binding({:remote, _}, %{profile: profile, client: %{route: route}}, :stdio)
       when is_binary(profile) and is_map(route) do
    profiles = Map.get(route, :profiles)
    expected = if is_map(profiles), do: Map.get(profiles, profile)

    configured =
      Enum.sort(Map.keys(route)) == [:address, :cacertfile, :certfile, :keyfile, :port, :profiles] and
        identifier(profile) == :ok and is_binary(expected) and
        Regex.match?(~r/\A[0-9a-f]{64}\z/, expected) and
        route_paths?(route) and route.port in 1..65_535

    if configured, do: :ok, else: {:error, Error.new(:invalid_custody)}
  end

  defp custody_binding(_, _, _), do: {:error, Error.new(:invalid_custody)}

  defp route_paths?(route) do
    Enum.all?([:address, :certfile, :keyfile, :cacertfile], fn key ->
      value = Map.get(route, key)

      is_binary(value) and byte_size(value) in 1..4096 and String.valid?(value) and
        not String.contains?(value, <<0>>)
    end)
  end

  defdelegate member(pid), to: Snakepit.Direct
  defdelegate reclaim(custody), to: Snakepit.Direct
  defdelegate await_ready(pid, timeout), to: Snakepit.Direct

  def context(pid, opts \\ []) do
    with {:ok, target, executor, options} <- Snakepit.Direct.context(pid) do
      SnakeBridge.Context.new(target, [executor: executor, executor_options: options] ++ opts)
    end
  end

  defdelegate stop(pid), to: Snakepit.Direct
end
