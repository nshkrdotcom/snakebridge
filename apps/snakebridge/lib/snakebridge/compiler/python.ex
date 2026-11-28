defmodule SnakeBridge.Compiler.Python do
  @moduledoc """
  Python owns parameter kinds and qualified target interpretation. The first
  emitter supports module callables, constructors and constant lookups.
  Instance methods use the dynamic, explicit receiver API. Unknown signature
  observations still support explicit positional vectors and literal kwargs.
  Stub acquisition, overload selection and member synthesis are future passes.
  """
  @behaviour SnakeBridge.Compiler.Frontend
  alias SnakeBridge.Compiler.IR
  alias SnakeBridge.Compiler.IR.Symbol

  @kinds [:positional_only, :positional, :var_positional, :keyword_only, :var_keyword]

  def type_extension("python", 1, {:qualified, path}) do
    if IR.identity?(path), do: :ok, else: {:error, :invalid_python_type}
  end

  def type_extension("python", 1, _), do: {:error, :invalid_python_type}
  def type_extension(ns, version, _), do: {:error, {:unsupported_type_extension, ns, version}}

  def binding(%Symbol{extensions: %{"python" => {1, %{operation: op} = ext}} = dialects} = symbol)
      when map_size(dialects) == 1 and map_size(ext) == 1 and op in [:call, :construct, :get] do
    with [module, name] <- symbol.identity,
         :ok <- check_shapes(symbol.signatures) do
      {:ok, %{operation: op, target: [module, name], arity: 3}}
    else
      {:error, _} = error -> error
      _ -> {:error, {:invalid_python_observation, symbol.identity}}
    end
  end

  def binding(%Symbol{extensions: other}), do: {:error, {:unsupported_dialect, other}}

  defp check_shapes(:unknown), do: :ok
  defp check_shapes(signatures), do: IR.check_all(signatures, &check_parameters(&1.parameters))

  defp check_parameters(:unknown), do: :ok

  defp check_parameters(params) do
    kinds =
      Enum.map(params, fn
        %{extensions: %{"python" => {1, kind}} = ext}
        when map_size(ext) == 1 and kind in @kinds ->
          kind

        _ ->
          :invalid
      end)

    names = Enum.map(params, & &1.name)
    ranks = Enum.map(kinds, fn kind -> Enum.find_index(@kinds, &(&1 == kind)) end)
    kind_params = Enum.zip(kinds, params)
    positional = Enum.filter(kind_params, fn {k, _} -> k in [:positional_only, :positional] end)

    variadic_default =
      Enum.any?(kind_params, fn {k, p} ->
        k in [:var_positional, :var_keyword] and p.default != :missing
      end)

    optional_then_required =
      positional
      |> Enum.drop_while(fn {_, p} -> p.default == :missing end)
      |> Enum.any?(fn {_, p} -> p.default == :missing end)

    if :invalid in kinds or length(Enum.uniq(names)) != length(names) or ranks != Enum.sort(ranks) or
         Enum.count(kinds, &(&1 == :var_positional)) > 1 or
         Enum.count(kinds, &(&1 == :var_keyword)) > 1 or
         optional_then_required or variadic_default do
      {:error, :invalid_python_parameter_shape}
    else
      :ok
    end
  end

  def emit(module, bindings, exports) do
    targets = Map.new(bindings, &{&1.name, {&1.operation, &1.target}})

    definitions =
      Enum.map(bindings, fn binding ->
        quote generated: true do
          @doc unquote(binding.symbol.doc || false)
          def unquote(binding.name)(context, positionals, kwargs) do
            operation = __snakebridge_operation__(unquote(binding.name), positionals, kwargs)
            SnakeBridge.invoke(context, operation)
          end
        end
      end)

    ast =
      quote generated: true do
        defmodule unquote(module) do
          @moduledoc false
          @targets unquote(Macro.escape(targets))
          def __snakebridge_exports__, do: unquote(Macro.escape(exports))

          def __snakebridge_operation__(name, args, kwargs) do
            case Map.fetch(@targets, name) do
              {:ok, {op, target}} -> SnakeBridge.Python.lower(op, target, args, kwargs)
              :error -> {:error, Snakepit.Contract.Error.new(:unknown_binding)}
            end
          end

          unquote_splicing(definitions)
        end
      end

    {:ok, Macro.to_string(ast) <> "\n"}
  end
end
