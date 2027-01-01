defmodule SnakeBridge.Compiler.Plan do
  @moduledoc "The only authority for selected targets, generated names and exports."
  @enforce_keys [:bindings]
  defstruct [:bindings, options: []]
  @opaque t :: %__MODULE__{bindings: [map()], options: keyword()}
end

defmodule SnakeBridge.Compiler.Artifact do
  @moduledoc "An immutable output value. Writing it belongs to explicit build tooling."
  @enforce_keys [:module, :path, :source, :exports]
  defstruct [:module, :path, :source, :exports]

  @type t :: %__MODULE__{
          module: String.t(),
          path: String.t(),
          source: String.t(),
          exports: [{String.t(), non_neg_integer()}]
        }
end

defmodule SnakeBridge.Compiler do
  @moduledoc """
  Pure offline compiler: recorded observations -> selected plan -> source data.

  There are no filesystem, process, clock, runtime-module loading or publication
  operations in this project. The emitter names the public runtime API in its
  output; it does not depend on or load that API. Python evaluates omitted
  defaults at call time. Recorded defaults only document that distinction.
  """
  alias SnakeBridge.Compiler.{Artifact, Identity, Observation, Plan, SemanticIR, Symbol}

  @max_selections 4096
  @reserved ~w(__snakebridge_definitions__ __snakebridge_bindings__ __snakebridge_interfaces__ after alias and case catch cond def defmodule do else end false fn for if import in nil not or quote raise receive require rescue true try unless unquote use when with module_info __info__ __struct__ __snakebridge_exports__ __snakebridge_abi__ __snakebridge_generation__)

  defdelegate normalize(observations), to: Observation
  defdelegate environment(observations), to: Observation

  def semantic_id, do: "snakebridge.compiler/5"
  def runtime_abi, do: "snakebridge.abi/2"
  def plan(symbols, selections, opts \\ [])

  def plan(symbols, selections, opts)
      when is_list(symbols) and is_list(selections) and is_list(opts) do
    with true <-
           Observation.bounded_list?(symbols, @max_selections) and
             Observation.bounded_list?(selections, @max_selections),
         {:ok, index} <- index(symbols),
         :ok <- validate_options(opts),
         {:ok, bindings} <- selected_bindings(index, selections, opts),
         :ok <- namespace_ownership(bindings, opts),
         :ok <- no_collisions(bindings) do
      {:ok,
       %Plan{
         bindings: Enum.sort_by(bindings, &{&1.module, &1.name, &1.arity}),
         options: canonical_options(opts)
       }}
    else
      false -> {:error, :selection_limit}
      {:error, _} = error -> error
    end
  end

  def plan(_, _, _), do: {:error, :invalid_selection}

  defp validate_options(opts) do
    keys = [
      :namespace,
      :reserved_modules,
      :missing_policy,
      :stub_only_policy,
      :input_identity,
      :library_origin
    ]

    if Keyword.keyword?(opts) and match?({:ok, _}, Keyword.validate(opts, keys)) and
         Keyword.get(opts, :missing_policy, :strict) in [:strict, :omit] and
         Keyword.get(opts, :stub_only_policy, :strict) in [:strict, :allow_unverified] and
         (is_nil(opts[:namespace]) or module?(opts[:namespace])) and
         Identity.valid_origin?(opts[:library_origin]) and
         valid_inputs?(opts),
       do: :ok,
       else: {:error, :invalid_plan_options}
  end

  defp valid_inputs?(opts) do
    (is_nil(opts[:input_identity]) or
       (is_binary(opts[:input_identity]) and byte_size(opts[:input_identity]) == 64)) and
      is_list(Keyword.get(opts, :reserved_modules, [])) and
      Enum.all?(Keyword.get(opts, :reserved_modules, []), &module?/1)
  end

  defp selected_bindings(index, selections, opts) do
    with {:ok, bindings} <-
           Observation.collect(selections, fn selection ->
             select_binding(index, selection, opts)
           end),
         do: {:ok, Enum.reject(bindings, &is_nil/1)}
  end

  defp select_binding(index, selection, opts) do
    case binding(index, selection, opts[:library_origin]) do
      {:ok, %{symbol: %{availability: :observed}} = selected} ->
        {:ok, selected}

      {:ok, %{symbol: %{availability: :stub_only}} = selected} ->
        if Keyword.get(opts, :stub_only_policy, :strict) == :allow_unverified,
          do: {:ok, selected},
          else: {:error, {:unverified_symbol, selection.identity}}

      {:error, {:missing_observation, _}} = error ->
        if Keyword.get(opts, :missing_policy, :strict) == :omit and
             Map.get(selection, :optional, false), do: {:ok, nil}, else: error

      error ->
        error
    end
  end

  defp namespace_ownership(bindings, opts) do
    namespace = opts[:namespace]
    reserved = Keyword.get(opts, :reserved_modules, [])

    owned = fn %{module: module} ->
      not Enum.any?(
        ["Snakepit", "SnakeBridge", "Elixir"],
        &(module == &1 or String.starts_with?(module, &1 <> "."))
      ) and
        module not in reserved and
        (is_nil(namespace) or module == namespace or
           String.starts_with?(module, namespace <> "."))
    end

    if Enum.all?(bindings, owned), do: :ok, else: {:error, :namespace_conflict}
  end

  def plan_encoding, do: "snakebridge.plan.etf/2"

  def canonical_options(opts) do
    opts
    |> Keyword.put_new(:missing_policy, :strict)
    |> Keyword.put_new(:stub_only_policy, :strict)
    |> Keyword.update(:reserved_modules, [], &Enum.sort/1)
    |> Enum.sort()
  end

  def plan_digest(%Plan{} = plan),
    do:
      digest(
        :erlang.term_to_binary({plan_encoding(), plan.bindings, plan.options}, [:deterministic])
      )

  def interfaces(%Plan{bindings: bindings}) do
    bindings
    |> Enum.map(fn b ->
      pair = SemanticIR.identity(b.ir)
      %{"operation_id" => pair.operation_id, "interface_hash" => pair.interface_id}
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  def bindings(%Plan{bindings: rows}), do: SemanticIR.binding_index(rows)
  def interface_digest(%Plan{} = plan), do: Identity.digest(interfaces(plan))
  def generation_id(%Plan{} = plan), do: generation_id_from_digest(plan_digest(plan))

  def generation_id_from_digest(hash),
    do:
      digest(
        :erlang.term_to_binary({semantic_id(), runtime_abi(), plan_encoding(), hash}, [
          :deterministic
        ])
      )

  defp digest(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  def emit(%Plan{bindings: bindings} = plan) do
    generation = generation_id(plan)
    files = bindings |> Enum.group_by(& &1.module) |> Enum.sort_by(&elem(&1, 0))

    {:ok,
     Enum.map(files, fn {module, selected} ->
       pairs = interfaces(%{plan | bindings: selected})
       index = SemanticIR.binding_index(selected)
       authority = authority_source(selected)

       header =
         "  @moduledoc \"Generated Python exports. Pass an explicit context first.\"\n" <>
           authority <>
           "  def __snakebridge_bindings__, do: #{inspect(index, limit: :infinity)}\n" <>
           "  def __snakebridge_interfaces__, do: #{inspect(pairs, limit: :infinity)}\n" <>
           "  def __snakebridge_abi__, do: 2\n" <>
           "  def __snakebridge_generation__, do: #{inspect(generation)}\n"

       artifact(module, selected, header, &definition/1)
     end)}
  end

  def emit(_), do: {:error, :invalid_plan}

  @doc "Compare supplied compiler/runtime observations; never load a BEAM or read a file."
  def verify_exports(%Plan{bindings: bindings}, actual) when is_map(actual) do
    expected =
      bindings
      |> Enum.group_by(& &1.module)
      |> Map.new(fn {m, rows} -> {m, Enum.sort(exports(rows))} end)

    actual = Map.new(actual, fn {module, exports} -> {module, Enum.sort(exports)} end)

    if expected == actual,
      do: :ok,
      else: {:error, {:export_mismatch, %{expected: expected, actual: actual}}}
  end

  def verify_exports(_, _), do: {:error, :invalid_exports}

  defp index(symbols) do
    Enum.reduce_while(symbols, {:ok, %{}}, fn
      %Symbol{identity: identity} = symbol, {:ok, acc} ->
        if Map.has_key?(acc, identity),
          do: {:halt, {:error, {:duplicate_observation, identity}}},
          else: {:cont, {:ok, Map.put(acc, identity, symbol)}}

      _, _ ->
        {:halt, {:error, :invalid_observation}}
    end)
  end

  defp binding(index, %{module: module, name: name, identity: identity}, origin) do
    with true <- module?(module) and name?(name),
         {:ok, symbol} <- Map.fetch(index, identity),
         :ok <- available_shape(symbol) do
      project_python(symbol, module, name, origin)
    else
      false -> {:error, :invalid_selection}
      :error -> {:error, {:missing_observation, identity}}
      {:error, _} = error -> error
    end
  end

  defp binding(_, _, _), do: {:error, :invalid_selection}

  @doc "Lower one recorded candidate once. No selection or observation during emission."
  def project_python(%Symbol{} = symbol, module, name, origin) do
    if module?(module) and name?(name) and available_shape(symbol) == :ok and
         Observation.route?(symbol.route, symbol.identity) do
      ir = SemanticIR.python(symbol, origin)
      receiver? = ir.lowering.receiver
      fixed = fixed_args(symbol)

      arity =
        cond do
          fixed -> length(fixed) + 1
          receiver? -> 4
          true -> 3
        end

      {:ok,
       %{
         module: module,
         name: name,
         arity: arity,
         fixed: fixed,
         receiver?: receiver?,
         symbol: symbol,
         ir: ir
       }}
    else
      {:error, :invalid_selection}
    end
  end

  @doc "Construct the emitter input from already lowered, selected bindings."
  def planned_python(bindings, opts) do
    with :ok <- validate_options(opts),
         :ok <- namespace_ownership(bindings, opts),
         :ok <- no_collisions(bindings) do
      {:ok,
       %Plan{
         bindings: Enum.sort_by(bindings, &{&1.module, &1.name, &1.arity}),
         options: canonical_options(opts)
       }}
    end
  end

  # Only specialize one unambiguous, fully required positional shape.
  def fixed_args(%{kind: :call, signatures: [%{parameters: params}]}) when is_list(params) do
    if length(params) <= 32 and
         Enum.all?(
           params,
           &(&1.kind in [:positional_only, :positional_or_keyword] and &1.default == :missing)
         ),
       do: Enum.with_index(params, fn _, i -> "arg#{i}" end)
  end

  def fixed_args(_), do: nil

  defp available_shape(%{kind: nil, identity: identity}),
    do: {:error, {:missing_observation, identity}}

  defp available_shape(%{activity: activity}) when activity in ["async", "stream"],
    do: {:error, :requires_activity_adapter}

  defp available_shape(_), do: :ok

  def module?(value),
    do:
      is_binary(value) and byte_size("Elixir." <> value) <= 255 and
        length(String.split(value, ".")) <= 32 and
        not Enum.any?(
          String.split(value, "."),
          &Regex.match?(~r/\A(con|prn|aux|nul|com[1-9]|lpt[1-9])\z/i, &1)
        ) and Regex.match?(~r/\A[A-Z][A-Za-z0-9_]*(\.[A-Z][A-Za-z0-9_]*)*\z/, value)

  def name?(value), do: export_name?(value) and byte_size(outcome_name(value)) <= 128

  defp export_name?(value),
    do:
      is_binary(value) and byte_size(value) <= 128 and value not in @reserved and
        Regex.match?(~r/\A[a-z][a-z0-9_]*[!?]?\z/, value)

  defp arity?(n), do: is_integer(n) and n in 1..255

  def valid_exports?(exports) do
    length(exports) <= 2 * @max_selections and Enum.uniq(exports) == exports and
      Enum.all?(exports, fn
        [name, arity] -> export_name?(name) and arity?(arity)
        _ -> false
      end)
  end

  def outcome_name(name) do
    stem = String.trim_trailing(String.trim_trailing(name, "!"), "?")
    stem <> "_outcome" <> String.replace_prefix(name, stem, "")
  end

  def arities(%{ir: ir, arity: n}) do
    opt_pos = get_in(ir.lowering.monomorphization || %{}, [:optional_positionals]) || []
    opt_total = Enum.count(Map.get(ir.semantic, :parameters, []), &match?(%{required: false}, &1))
    has_kw = SemanticIR.options?(ir) and length(opt_pos) < opt_total
    max_arity = n + length(opt_pos) + if(has_kw, do: 1, else: 0)
    Enum.to_list(n..max_arity)
  end

  def arities(%{arities: arities}), do: arities
  def arities(%{arity: n}), do: [n]

  def exports(rows) do
    for row <- rows,
        arity <- arities(row),
        name <- [row.name, outcome_name(row.name)],
        do: {name, arity}
  end

  def validate_selection(rows) do
    signatures = for row <- rows, {name, arity} <- exports([row]), do: {row[:module], name, arity}
    pairs = Enum.map(rows, &reference(SemanticIR.identity(&1.ir)))

    cond do
      length(signatures) > 2 * @max_selections or
          Enum.any?(signatures, fn {_, name, arity} ->
            not export_name?(name) or not arity?(arity)
          end) ->
        {:error, :invalid_signature}

      Enum.uniq(signatures) != signatures ->
        {:error, {:duplicate_export, signatures}}

      Enum.uniq(pairs) != pairs ->
        {:error, :ambiguous_dispatch_pair}

      true ->
        :ok
    end
  end

  defp no_collisions(bindings) do
    modules = bindings |> Enum.map(& &1.module) |> Enum.uniq()
    paths = Enum.map(modules, &String.downcase(output_path(&1)))

    if length(Enum.uniq(paths)) != length(paths),
      do: {:error, {:output_path_collision, modules}},
      else: validate_selection(bindings)
  end

  @doc false
  def artifact(module, rows, header, renderer) do
    signatures = exports(rows)

    source =
      "defmodule #{module} do\n" <>
        "  def __snakebridge_exports__, do: #{inspect(signatures, limit: :infinity)}\n" <>
        header <> "\n" <> Enum.map_join(rows, "\n", renderer) <> "end\n"

    %Artifact{module: module, path: output_path(module), source: source, exports: signatures}
  end

  def output_path(module) do
    path = module |> String.split(".") |> Enum.map_join("/", &Macro.underscore/1)
    path <> ".ex"
  end

  # Emitted metadata is for trusted release installation only. Wrappers
  # submit a semantic pair and input without consulting this definition.
  def authority_source(rows) do
    entries =
      Enum.map(rows, fn %{ir: ir} ->
        ids = SemanticIR.identity(ir)

        native =
          case ir.language do
            :python ->
              python_descriptor(ir)

            :rust ->
              Map.merge(ids, %{abi: ir.abi, args: ir.lowering.args, result: ir.lowering.result})
          end

        %{
          ref: reference(ids),
          binding_id: ids.binding_id,
          spec: %{
            native: native,
            shared: ir.equivalence != nil,
            contract: ir.equivalence && ir.equivalence.semantic
          }
        }
      end)

    "  @doc false\n  def __snakebridge_definitions__, do: #{inspect(entries, limit: :infinity, printable_limit: :infinity)}\n"
  end

  def reference(ids),
    do: %{"operation_id" => ids.operation_id, "interface_hash" => ids.interface_id}

  def python_descriptor(%SemanticIR{language: :python, abi: "snakebridge.python/2"} = ir) do
    Map.merge(SemanticIR.identity(ir), %{
      abi: 2,
      kind: ir.kind,
      module: ir.lowering.module,
      path: ir.lowering.path
    })
  end

  def wrapper(name, params, types, result, doc, body) do
    raw = outcome_name(name)
    signature = "SnakeBridge.Context.t()" <> types

    """
      @doc #{inspect(doc, printable_limit: :infinity)}
      @spec #{name}(#{signature}) :: SnakeBridge.Result.t(#{result})
      def #{name}(#{params}), do: SnakeBridge.Result.project(#{raw}(#{params}))

      @doc "Attempt the operation once and return its full settlement."
      @spec #{raw}(#{signature}) :: Snakepit.Core.Outcome.t()
      def #{raw}(#{params}), do: #{body}
    """
  end

  defp definition(%{fixed: names} = binding) when is_list(names) do
    params = Enum.join(["ctx" | names], ", ")
    args = Enum.join(names, ", ")
    types = Enum.map_join(names, "", fn _ -> ", Snakepit.Core.Value.t()" end)
    ref = inspect(reference(SemanticIR.identity(binding.ir)))
    [sig] = binding.symbol.signatures
    signature = Enum.map_join(sig.parameters, ", ", & &1.name)

    doc =
      "#{Enum.join(binding.symbol.identity, ".")}(#{signature}).\n\n" <>
        (binding.symbol.doc || "")

    wrapper(
      binding.name,
      params,
      types,
      "Snakepit.Core.Value.t()",
      doc,
      if(binding.ir.equivalence,
        do: ~s|SnakeBridge.Runtime.call(ctx, #{ref}, %{"arg0" => #{args}}, :copy)|,
        else: "SnakeBridge.Runtime.call(ctx, #{ref}, {:python, [#{args}], %{}}, :dynamic)"
      )
    )
  end

  defp definition(%{receiver?: true} = binding) do
    ref = inspect(reference(SemanticIR.identity(binding.ir)))
    origin = Enum.join(binding.symbol.identity, ".")

    wrapper(
      binding.name,
      "context, receiver, args, kwargs",
      ", Snakepit.Core.Handle.t(), list(), map() | list()",
      "Snakepit.Core.Value.t()",
      "Calls #{origin} on the same scoped receiver. Omitted arguments remain absent; nil means Python None.\n\n" <>
        (binding.symbol.doc || ""),
      "SnakeBridge.Runtime.call(context, #{ref}, {:python, receiver, args, kwargs}, :dynamic)"
    )
  end

  defp definition(binding) do
    ref = inspect(reference(SemanticIR.identity(binding.ir)))
    origin = Enum.join(binding.symbol.identity, ".")

    doc =
      "Calls #{origin}. Omit absent defaults. Explicit nil means Python None.\n\n" <>
        (binding.symbol.doc || "")

    wrapper(
      binding.name,
      "context, args, kwargs",
      ", list(), map() | list()",
      "Snakepit.Core.Value.t()",
      doc,
      if(binding.ir.equivalence,
        do: ~s|SnakeBridge.Runtime.call(context, #{ref}, {:shared, args, kwargs}, :copy)|,
        else: "SnakeBridge.Runtime.call(context, #{ref}, {:python, args, kwargs}, :dynamic)"
      )
    )
  end
end
