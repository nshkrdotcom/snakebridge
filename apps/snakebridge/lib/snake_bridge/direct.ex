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
         {:ok, resolved} <- SnakeBridge.Launch.resolve(opts[:profile]) do
      definitions = definitions(resolved)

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
            release: resolved.release,
            handler: resolved.handler,
            access_profile: resolved.access_profile,
            principal: opts[:principal],
            interaction: Keyword.get(opts, :interaction, :managed),
            transport_config: Keyword.get(opts, :transport_config, %{}),
            admission_policy: Keyword.get(opts, :admission_policy)
          },
          opts[:custody]
        )
      end
    end
  end

  defp definitions(%{binding_abi: "snakebridge.owned/3", entries: entries}) do
    Enum.map(entries, fn entry ->
      %Definition{
        ref: entry["ref"],
        binding_id: entry["binding_id"],
        adapter: SnakeBridge.Linked,
        result: if(SnakeBridge.Linked.returns_handle?(entry["output"]), do: :handle, else: :copy),
        consumes: SnakeBridge.Linked.handle_slots(entry["parameters"], "consume"),
        mutates: SnakeBridge.Linked.handle_slots(entry["parameters"], "borrow_mut"),
        spec: entry
      }
    end)
  end

  defp definitions(%{binding_abi: "snakebridge.python/2", entries: []}), do: []

  defp definitions(%{binding_abi: "snakebridge.python/2", entries: %{"exports" => entries}}) do
    Enum.map(entries, fn e ->
      native = %{
        abi: 2,
        operation_id: e["operation_id"],
        interface_id: e["interface_id"],
        kind: reflection_kind(e["kind"]),
        module: e["module"],
        path: e["path"]
      }

      %Definition{
        ref: Snakepit.Core.OperationRef.new(e["operation_id"], e["interface_id"]),
        binding_id: e["binding_id"],
        adapter: SnakeBridge.Authority,
        result: :dynamic,
        spec: %{native: native, shared: false, contract: nil}
      }
    end)
  end

  defp reflection_kind(name) do
    Map.fetch!(
      %{
        "call" => :call,
        "construct" => :construct,
        "class_method" => :class_method,
        "static_method" => :static_method,
        "get" => :get,
        "method" => :method,
        "attr" => :attr,
        "set_attr" => :set_attr
      },
      name
    )
  end

  defp options(opts) do
    required = [:profile, :custody, :principal]
    allowed = required ++ [:channel, :id, :interaction, :transport_config, :admission_policy]

    if Keyword.keyword?(opts) and Enum.uniq(Keyword.keys(opts)) == Keyword.keys(opts) and
         required -- Keyword.keys(opts) == [] and Keyword.keys(opts) -- allowed == [],
       do: :ok,
       else: {:error, Error.new(:invalid_profile)}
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
