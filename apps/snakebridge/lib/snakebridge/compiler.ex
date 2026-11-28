defmodule SnakeBridge.Compiler do
  @moduledoc """
  Offline, read-only binding compiler. Supply checked-in Symbol observations
  and a bounded, trusted allowlist of {Elixir alias, qualified guest identity}.
  No discovery, lifecycle, application configuration or filesystem effects occur.

  One v1 convenience export per symbol accepts (context, positional_list,
  literal_kwargs_map). Its arity is always three. This preserves exact guest
  arguments and omission; parameter facts are retained for later audited
  positional-sugar lowering. Generated modules expose metadata projections
  separately under reserved names. Publication into a managed build root stays
  unavailable until a coherent writer/reader/crash protocol is implemented.
  """
  alias SnakeBridge.Compiler.IR
  alias SnakeBridge.Compiler.IR.Symbol
  alias SnakeBridge.Compiler.{Plan, Python}

  @max_entries 1024
  @reserved [
    :module_info,
    :__info__,
    :behaviour_info,
    :__struct__,
    :__snakebridge_operation__,
    :__snakebridge_exports__,
    :and,
    :or,
    :not,
    :in,
    :when,
    :do,
    :end,
    :fn,
    :after,
    :else,
    :rescue,
    :catch,
    true,
    false,
    nil
  ]

  def plan(observations, selections), do: plan(observations, selections, Python)

  @doc "Choose a trusted frontend explicitly. The planner knows no guest calling convention."
  def plan(observations, selections, frontend)
      when is_list(observations) and is_list(selections) and is_atom(frontend) do
    with true <- IR.bounded?(observations, @max_entries) and IR.bounded?(selections, @max_entries),
         :ok <- validate_frontend(frontend),
         {:ok, index} <- index(observations),
         {:ok, bindings} <- select(index, selections, frontend) do
      ordered = Enum.sort_by(bindings, & &1.name)

      {:ok,
       %Plan{
         frontend: frontend,
         bindings: ordered,
         exports: Enum.map(ordered, &{&1.name, &1.arity})
       }}
    else
      false -> {:error, :selection_limit}
      {:error, _} = error -> error
    end
  end

  def plan(_, _, _), do: {:error, :invalid_manifest}

  defp validate_frontend(frontend) do
    if Code.ensure_loaded?(frontend) and function_exported?(frontend, :type_extension, 3) and
         function_exported?(frontend, :binding, 1) and function_exported?(frontend, :emit, 3),
       do: :ok,
       else: {:error, :invalid_frontend}
  end

  defp index(observations) do
    Enum.reduce_while(observations, {:ok, %{}}, fn
      %Symbol{identity: identity, provenance: provenance} = symbol, {:ok, index}
      when is_list(identity) and is_map(provenance) and map_size(provenance) > 0 ->
        cond do
          not IR.identity?(identity) ->
            {:halt, {:error, :invalid_identity}}

          Map.has_key?(index, identity) ->
            {:halt, {:error, {:duplicate_observation, identity}}}

          true ->
            {:cont, {:ok, Map.put(index, identity, symbol)}}
        end

      _, _ ->
        {:halt, {:error, :invalid_observation}}
    end)
  end

  defp select(index, selections, frontend) do
    Enum.reduce_while(selections, {:ok, %{}}, fn
      {name, identity}, {:ok, acc} when is_atom(name) ->
        with :ok <- validate_name(name, acc),
             {:ok, symbol} <- fetch(index, identity),
             :ok <- Symbol.validate(symbol, frontend),
             {:ok, %{arity: arity} = target} when arity in 0..255 <- frontend.binding(symbol),
             true <-
               is_nil(symbol.doc) or
                 (is_binary(symbol.doc) and byte_size(symbol.doc) <= 65_536 and
                    String.valid?(symbol.doc)) do
          binding = Map.merge(target, %{name: name, symbol: symbol})
          {:cont, {:ok, Map.put(acc, name, binding)}}
        else
          false -> {:halt, {:error, {:invalid_doc, identity}}}
          {:error, _} = error -> {:halt, error}
          _ -> {:halt, {:error, {:invalid_frontend_result, identity}}}
        end

      _, _ ->
        {:halt, {:error, :invalid_selection}}
    end)
    |> case do
      {:ok, bindings} -> {:ok, Map.values(bindings)}
      error -> error
    end
  end

  defp validate_name(name, acc) do
    cond do
      Map.has_key?(acc, name) ->
        {:error, {:duplicate_alias, name}}

      name in @reserved or not Regex.match?(~r/\A[a-z][a-z0-9_]*[!?]?\z/, Atom.to_string(name)) ->
        {:error, {:invalid_alias, name}}

      true ->
        :ok
    end
  end

  defp fetch(index, identity) do
    case Map.fetch(index, identity) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, {:missing_observation, identity}}
    end
  end

  def emit(%Plan{frontend: frontend, bindings: bindings, exports: exports}, module)
      when is_atom(module) do
    if Regex.match?(~r/\AElixir(\.[A-Z][A-Za-z0-9_]*)+\z/, Atom.to_string(module)) do
      frontend.emit(module, bindings, exports)
    else
      {:error, :invalid_output_module}
    end
  end

  def emit(_plan, _module), do: {:error, :invalid_output_module}

  @doc "Filesystem publication requires isolated readers and ownership of the output root."
  def publish(_plan, _root), do: {:error, :publication_unavailable}
end
