defmodule SnakeBridge.Compiler.OperationIR do
  @moduledoc """
  Canonical boundary semantics. Built once from reviewed frontend evidence.
  Native lowering records and public wrapper spelling accompany, but do not
  redefine, the semantic contract. This is not a shared source-language AST.
  The initial executable lowering subset covers Python bounded dynamic and owned
  Rust scalar calls. Records, resources, transfers and other activities require
  separately reviewed lowering and qualification; shape declarations are not support.
  """
  alias SnakeBridge.Compiler.{Identity, Schema}
  @enforce_keys [:language, :origin, :item, :projection, :abi, :kind, :semantic, :lowering]
  defstruct @enforce_keys ++ [equivalence: nil]

  def required(name, type), do: %{name: name, type: type, required: true}

  def linked(language, library, symbol, projection, parameters, output, errors, lowering) do
    names = Enum.map(parameters, & &1.name)

    unless length(names) <= 64 and Enum.uniq(names) == names and
             Enum.all?(names, &Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, &1)),
           do: raise(ArgumentError, "invalid linked parameters")

    %__MODULE__{
      language: language,
      origin: %{status: :declared, family: library},
      item: symbol,
      projection: to_string(projection),
      kind: :call,
      abi: "owned/2",
      semantic: %{parameters: parameters, output: output, errors: errors, conversion: projection},
      lowering: lowering
    }
  end

  def linked_projection(ir, name, source, evidence, doc) do
    fixed = for %{required: true, name: key} <- ir.semantic.parameters, do: key

    %{
      ir: ir,
      name: name,
      source: source,
      evidence: evidence,
      doc: doc,
      fixed: fixed,
      arity: 1 + length(fixed)
    }
  end

  def options?(ir),
    do: Enum.any?(Map.get(ir.semantic, :parameters, []), &match?(%{required: false}, &1))

  @doc "A reviewed declaration enters the same selection, identity and emission path as discovery."
  def declared(language, signature, evidence), do: Schema.declare(language, signature, evidence)

  # The build authority supplies qualified mappings over exact native bindings.
  # Foreign observations alone cannot declare equivalence.
  defmodule Equivalence do
    @moduledoc "Evidence used to compare operation identities."
    @enforce_keys [
      :family,
      :item,
      :projection,
      :kind,
      :semantic,
      :native_binding_id,
      :qualification_id
    ]
    defstruct @enforce_keys
  end

  def qualify(
        %__MODULE__{equivalence: nil, origin: %{status: :declared}} = ir,
        %Equivalence{} = eq
      ) do
    if eq.native_binding_id == identity(ir).binding_id and
         Enum.all?(
           [eq.family, eq.item, eq.projection, eq.qualification_id],
           &(is_binary(&1) and byte_size(&1) in 1..512)
         ) and
         eq.kind == ir.kind and supported_mapping?(ir, eq.semantic),
       do: {:ok, %{ir | equivalence: eq}},
       else: {:error, :unqualified_mapping}
  end

  def qualify(_, _), do: {:error, :unqualified_mapping}

  # The only common conversion currently proposed is positional UTF-8 echo.
  # Membership still needs an external qualification decision for both releases.
  defp supported_mapping?(%{kind: :call} = ir, semantic)
       when semantic == %{input: :utf8, output: :utf8, effects: :none} do
    ir.language == :python or
      match?(%{language: :rust, lowering: %{args: ["String"], result: "String"}}, ir)
  end

  defp supported_mapping?(_, _), do: false

  def binding_index(rows) do
    Map.new(rows, fn row ->
      ids = identity(row.ir)
      {%{"operation_id" => ids.operation_id, "interface_id" => ids.interface_id}, ids.binding_id}
    end)
  end

  def python(symbol, origin) do
    shapes =
      case symbol.signatures do
        :unknown ->
          :bounded_dynamic

        variants ->
          Enum.map(variants, fn sig ->
            parameters =
              parameters(sig)

            {parameters, sig.returns}
          end)
          |> Enum.sort_by(&Identity.sort_key/1)
      end

    receiver = symbol.kind in [:method, :attr, :set_attr]

    %__MODULE__{
      language: :python,
      origin: Identity.origin(:python, origin, symbol.route["module"]),
      item: symbol.identity,
      projection: "direct",
      abi: "snakebridge.python/2",
      kind: symbol.kind,
      semantic: %{
        signatures: shapes,
        receiver: receiver,
        resources: symbol.resource,
        effects: symbol.effects,
        activity: symbol.activity,
        values: :bounded_dynamic,
        settlement: :snakepit_outcome,
        cancellation: :no_rollback
      },
      lowering: %{
        module: symbol.route["module"],
        path: if(receiver, do: [List.last(symbol.route["path"])], else: symbol.route["path"]),
        receiver: receiver
      }
    }
  end

  defp parameters(sig) do
    case sig.parameters do
      :unknown -> :unknown
      params -> Enum.map(params, &Map.take(&1, [:name, :kind, :type, :default]))
    end
  end

  def rust(row, origin) do
    [dependency_alias | item] = String.split(row.path, "::")

    %__MODULE__{
      language: :rust,
      origin: Identity.origin(:rust, origin, dependency_alias),
      item: item,
      projection: "direct",
      abi: "snakebridge.rust/1",
      kind: :call,
      semantic: %{
        parameters: Enum.map(row.args, &%{type: rust_type(&1), ownership: :owned}),
        result: rust_type(row.result),
        effects: :unknown,
        activity: :unary,
        resources: :none,
        settlement: :snakepit_outcome,
        cancellation: :no_rollback
      },
      lowering: %{path: row.path, args: row.args, result: row.result}
    }
  end

  defp rust_type("String"), do: %{kind: :text, encoding: :utf8}
  defp rust_type("bool"), do: %{kind: :boolean}
  defp rust_type("i64"), do: %{kind: :integer, signed: true, bits: 64}

  @doc "Public, JSON-safe view of the canonical planned semantics."
  def review(%__MODULE__{} = ir) do
    Map.merge(identity(ir), %{
      kind: to_string(ir.kind),
      lowering: ir.abi,
      schema: Schema.version(),
      semantic: public_data(if(ir.equivalence, do: ir.equivalence.semantic, else: ir.semantic)),
      equivalence: public_data(ir.equivalence)
    })
  end

  defp public_data(value) when is_tuple(value), do: value |> Tuple.to_list() |> public_data()
  defp public_data(value) when is_list(value), do: Enum.map(value, &public_data/1)
  defp public_data(%_{} = value), do: value |> Map.from_struct() |> public_data()

  defp public_data(value) when is_map(value),
    do: Map.new(value, fn {k, v} -> {to_string(k), public_data(v)} end)

  defp public_data(value) when is_atom(value) and value not in [nil, true, false],
    do: to_string(value)

  defp public_data(value), do: value

  @doc "Only this semantic projection participates in interface identity."
  def identity(%__MODULE__{} = ir), do: Identity.operation(ir)
end
