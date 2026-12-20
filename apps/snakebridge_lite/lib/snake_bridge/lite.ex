defmodule SnakeBridge.Lite do
  @moduledoc """
  One explicit context per independent executor. Generated functions call the
  shared Runtime directly. Only acquisition and shutdown use this module.
  """
  alias SnakeBridge.Context
  alias Snakepit.Core.Error
  @enforce_keys [:client, :context]
  defstruct @enforce_keys

  @doc "Borrow a local operation executor without starting a worker."
  def bind(target, executor, context_options \\ []) do
    with {:ok, client} <- Snakepit.Lite.bind(target, executor, Keyword.get(context_options, :executor_options, [])),
         {:ok, context} <- Context.new(target, [{:executor, executor} | context_options]) do
      {:ok, %__MODULE__{client: client, context: context}}
    end
  end

  @doc "A trusted profile adapter may supply deployment options; never derive a module from a library name."
  def connect_profile(supervisor, profile, opts) when is_atom(profile) and is_list(opts) do
    with true <- Code.ensure_loaded?(profile) and function_exported?(profile, :deployment, 1),
         {:ok, deployment, context_opts} <- profile.deployment(opts),
         true <- Keyword.keyword?(context_opts) and not Keyword.has_key?(context_opts, :executor) and
                   not Keyword.has_key?(context_opts, :executor_options),
         {:ok, client} <- Snakepit.Lite.connect(supervisor, deployment) do
      controls = [executor: client.executor, executor_options: client.executor_options]
      case Context.new(client.target, controls ++ context_opts) do
        {:ok, ctx} -> {:ok, %__MODULE__{client: client, context: ctx}}
        error -> Snakepit.Lite.stop(client); error
      end
    else
      false -> {:error, Error.new(:unsupported_language)}
      error -> error
    end
  end

  def connect(supervisor, language, opts) when language in [:python, :rust] and is_list(opts) do
    with true <- Keyword.keyword?(opts) and length(opts) == length(Keyword.keys(opts) |> Enum.uniq()),
         {context_opts, deployment} <- Keyword.pop(opts, :context, []),
         true <- Keyword.keyword?(context_opts) and not Keyword.has_key?(deployment, :guest),
         true <- not Keyword.has_key?(context_opts, :executor) and
                   not Keyword.has_key?(context_opts, :executor_options),
         {:ok, options} <- defaults(language, deployment),
         {:ok, client} <- Snakepit.Lite.connect(supervisor, options) do
      controls = [executor: client.executor, executor_options: client.executor_options]
      case Context.new(client.target, controls ++ context_opts) do
        {:ok, ctx} -> {:ok, %__MODULE__{client: client, context: ctx}}
        error ->
          Snakepit.Lite.stop(client)
          error
      end
    else
      false -> {:error, Error.new(:invalid_client_options)}
      error -> error
    end
  end
  def connect(_, _, _), do: {:error, Error.new(:unsupported_language)}

  @doc "Observe a stateless replacement becoming ready without retrying an invocation."
  def await_ready(%__MODULE__{client: client}, timeout_ms),
    do: Snakepit.Lite.await_ready(client, timeout_ms)

  def stop(%__MODULE__{client: client}), do: Snakepit.Lite.stop(client)

  defp defaults(language, opts) do
    route = Keyword.get(opts, :transport, if(language == :rust, do: :socket, else: :grpc))
    {roots, opts} = Keyword.pop(opts, :module_roots, [])
    mode = Keyword.get(opts, :admission_mode, :contract_bound)
    {table, opts} = Keyword.pop(opts, :export_table)
    guest = %{language: language, module_roots: roots, admission_mode: mode, export_table: table}
    opts = Keyword.merge(opts, guest: guest, transport: route)
    valid_roots = is_list(roots) and Enum.all?(roots, &(is_binary(&1) and Path.type(&1) == :absolute))
    cond do
      not valid_roots or (roots != [] and language != :python) -> {:error, Error.new(:invalid_module_roots)}
      mode not in [:contract_bound, :trusted_dynamic] -> {:error, Error.new(:invalid_admission_mode)}
      mode == :trusted_dynamic and (language != :python or table != nil) ->
        {:error, Error.new(:invalid_trust_profile)}
      language == :python and mode == :contract_bound and
          Keyword.get(opts, :custody, :sub_direct) == :sub_direct and
          route != :nif and not (is_binary(table) and Path.type(table) == :absolute) ->
        {:error, Error.new(:missing_export_table)}
      true -> select(language, route, opts)
    end
  end

  defp select(language, route, opts) do
    case {language, route} do
      {:python, :nif} -> {:error, Error.new(:unsupported_language)}
      {:rust, :nif} -> {:ok, Keyword.put_new(opts, :backend, SnakeBridge.Rust.NIF)}
      _ -> {:ok, opts}
    end
  end
end
