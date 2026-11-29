defmodule SnakeBridge.Compiler.Plan do
  @moduledoc "The only authority for selected targets, generated names and exports."
  @enforce_keys [:bindings]
  defstruct [:bindings]
  @type t :: %__MODULE__{bindings: [map()]}
end

defmodule SnakeBridge.Compiler.Artifact do
  @moduledoc "An immutable output value. Writing it belongs to explicit build tooling."
  @enforce_keys [:module, :path, :source, :exports]
  defstruct [:module, :path, :source, :exports]
  @type t :: %__MODULE__{module: String.t(), path: String.t(), source: String.t(), exports: [{String.t(), non_neg_integer()}]}
end

defmodule SnakeBridge.Compiler do
  @moduledoc """
  Pure offline compiler: recorded observations -> selected plan -> source data.

  There are no filesystem, process, clock, runtime-module loading or publication
  operations in this project. The emitter names the public runtime API in its
  output; it does not depend on or load that API. Python evaluates omitted
  defaults at call time. Recorded defaults only document that distinction.
  """
  alias SnakeBridge.Compiler.{Artifact, Observation, Plan, Symbol}

  @reserved ~w(after alias and case catch cond def defmodule do else end false fn for if import in nil not or quote raise receive require rescue true try unless unquote use when with module_info __info__ __struct__ __snakebridge_exports__)

  defdelegate normalize(observations), to: Observation
  defdelegate environment(observations), to: Observation

  def plan(symbols, selections) when is_list(symbols) and is_list(selections) do
    with true <- Observation.bounded_list?(symbols, 4096) and Observation.bounded_list?(selections, 4096),
         {:ok, index} <- index(symbols),
         {:ok, bindings} <- Observation.collect(selections, &binding(index, &1)),
         :ok <- no_collisions(bindings) do
      {:ok, %Plan{bindings: Enum.sort_by(bindings, &{&1.module, &1.name, &1.arity})}}
    else
      false -> {:error, :selection_limit}
      {:error, _} = error -> error
    end
  end
  def plan(_, _), do: {:error, :invalid_selection}

  def emit(%Plan{bindings: bindings}) do
    files = bindings |> Enum.group_by(& &1.module) |> Enum.sort_by(&elem(&1, 0))
    {:ok, Enum.map(files, fn {module, selected} ->
      exports = Enum.map(selected, &{&1.name, &1.arity})
      definitions = Enum.map_join(selected, "\n", &definition/1)
      source = "defmodule #{module} do\n  @moduledoc false\n" <>
        "  def __snakebridge_exports__, do: #{inspect(exports, limit: :infinity)}\n\n" <>
        definitions <> "end\n"
      %Artifact{module: module, path: output_path(module), source: source, exports: exports}
    end)}
  end
  def emit(_), do: {:error, :invalid_plan}

  @doc "Compare supplied compiler/runtime observations; never load a BEAM or read a file."
  def verify_exports(%Plan{bindings: bindings}, actual) when is_map(actual) do
    expected = bindings |> Enum.group_by(& &1.module, &{&1.name, &1.arity})
    actual = Map.new(actual, fn {module, exports} -> {module, Enum.sort(exports)} end)
    if expected == actual, do: :ok, else: {:error, {:export_mismatch, %{expected: expected, actual: actual}}}
  end
  def verify_exports(_, _), do: {:error, :invalid_exports}

  defp index(symbols) do
    Enum.reduce_while(symbols, {:ok, %{}}, fn
      %Symbol{identity: identity} = symbol, {:ok, acc} ->
        if Map.has_key?(acc, identity), do: {:halt, {:error, {:duplicate_observation, identity}}},
          else: {:cont, {:ok, Map.put(acc, identity, symbol)}}
      _, _ -> {:halt, {:error, :invalid_observation}}
    end)
  end

  defp binding(index, %{module: module, name: name, identity: identity}) do
    with true <- module?(module) and name?(name),
         {:ok, symbol} <- Map.fetch(index, identity) do
      [python_module | path] = identity
      receiver? = symbol.kind in [:method, :attr, :set_attr]
      path = if receiver?, do: [List.last(path)], else: path
      descriptor = %{kind: symbol.kind, module: python_module, path: path}
      {:ok, %{module: module, name: name, arity: if(receiver?, do: 4, else: 3),
              receiver?: receiver?, descriptor: descriptor, symbol: symbol}}
    else
      false -> {:error, :invalid_selection}
      :error -> {:error, {:missing_observation, identity}}
    end
  end
  defp binding(_, _), do: {:error, :invalid_selection}

  defp module?(value), do: is_binary(value) and byte_size(value) <= 512 and length(String.split(value, ".")) <= 32 and Regex.match?(~r/\A[A-Z][A-Za-z0-9_]*(\.[A-Z][A-Za-z0-9_]*)*\z/, value)
  defp name?(value), do: is_binary(value) and byte_size(value) <= 128 and value not in @reserved and Regex.match?(~r/\A[a-z][a-z0-9_]*[!?]?\z/, value)

  defp no_collisions(bindings) do
    exports = Enum.map(bindings, &{&1.module, &1.name, &1.arity})
    modules = bindings |> Enum.map(& &1.module) |> Enum.uniq()
    paths = Enum.map(modules, &output_path/1)
    cond do
      length(Enum.uniq(exports)) != length(exports) -> {:error, {:duplicate_export, exports}}
      length(Enum.uniq(paths)) != length(paths) -> {:error, {:output_path_collision, modules}}
      true -> :ok
    end
  end

  defp output_path(module) do
    path = module |> String.split(".") |> Enum.map(&Macro.underscore/1) |> Enum.join("/")
    path <> ".ex"
  end

  defp definition(binding) do
    arguments = if binding.receiver?, do: "context, receiver, args, kwargs", else: "context, args, kwargs"
    descriptor = inspect(binding.descriptor, limit: :infinity, printable_limit: :infinity)
    descriptor = if binding.receiver?, do: "Map.put(#{descriptor}, :receiver, receiver)", else: descriptor
    doc = inspect(binding.symbol.doc || false, limit: :infinity, printable_limit: :infinity)
    "  @doc #{doc}\n" <>
      "  def #{binding.name}(#{arguments}) do\n" <>
      "    SnakeBridge.Runtime.invoke(context, #{descriptor}, args, kwargs)\n" <>
      "  end\n"
  end
end
