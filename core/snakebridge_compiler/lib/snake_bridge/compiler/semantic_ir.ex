defmodule SnakeBridge.Compiler.SemanticIR do
  @moduledoc """
  Stage 2 of the unified 3-stage IR (replaces OperationIR).

  Unifies boundary semantics across observed, declared, linked, and direct
  operations with a closed nominal type universe (`Schema`), explicit receiver
  and overload policy, per-item eligibility/CaptureLoss diagnostics, and a
  separate `LoweringPlan` record for target ABI/codegen details.
  """
  alias SnakeBridge.Compiler.{DiscoveryIR, Identity, LoweringPlan, Schema}

  @enforce_keys [:language, :origin, :item, :projection, :abi, :kind, :semantic, :lowering]
  defstruct @enforce_keys ++
              [
                canonical_item: nil,
                public_route: nil,
                receiver: nil,
                types: %{},
                overload_policy: :monomorphic,
                eligibility: :direct,
                loss_reasons: [],
                equivalence: nil
              ]

  def required(name, type), do: %{name: name, type: type, required: true}

  def linked(
        language,
        library,
        symbol,
        projection,
        parameters,
        output,
        errors,
        lowering,
        opts \\ []
      ) do
    names = Enum.map(parameters, & &1.name)

    unless length(names) <= 64 and Enum.uniq(names) == names and
             Enum.all?(names, &Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_]{0,63}\z/, &1)),
           do: raise(ArgumentError, "invalid linked parameters")

    plan =
      case lowering do
        %LoweringPlan{} = p -> p
        map when is_map(map) -> struct!(LoweringPlan, Map.put_new(map, :abi, "owned/3"))
      end

    parameters =
      native_order(parameters, plan.signature)
      |> Enum.with_index()
      |> Enum.map(fn {parameter, index} ->
        resolve_parameter(language, parameter, index, plan, Keyword.get(opts, :kind, :call))
      end)

    %__MODULE__{
      language: language,
      origin: %{status: :observed, family: library},
      canonical_item: Keyword.get(opts, :canonical_item, {library, symbol}),
      item: symbol,
      public_route: Keyword.get(opts, :public_route, symbol),
      projection: to_string(projection),
      kind: Keyword.get(opts, :kind, :call),
      receiver: Keyword.get(opts, :receiver),
      types: Keyword.get(opts, :types, %{}),
      overload_policy: Keyword.get(opts, :overload_policy, :monomorphic),
      eligibility: Keyword.get(opts, :eligibility, :direct),
      loss_reasons: Keyword.get(opts, :loss_reasons, []),
      abi: plan.abi,
      semantic: %{
        parameters: parameters,
        output: output,
        errors: errors,
        conversion: %{
          projection: projection,
          losses: conversion_losses(parameters, output),
          limits: %{depth: 32, nodes: 10_000, bytes: 1_048_576}
        }
      },
      lowering: plan
    }
  end

  defp native_order(parameters, [%{"parameters" => signature}]) when is_list(signature) do
    positions = signature |> Enum.with_index() |> Map.new(fn {p, index} -> {p["name"], index} end)

    parameters
    |> Enum.with_index()
    |> Enum.sort_by(fn {p, index} ->
      Map.get(positions, p.name, index)
    end)
    |> Enum.map(&elem(&1, 0))
  end

  defp native_order(parameters, _), do: parameters

  # Only this projection resolves the native parameter convention. Every
  # emitter, export parser and guest consumes its ordered semantic record.
  defp resolve_parameter(language, parameter, index, plan, call_kind) do
    signature =
      case plan.signature do
        [%{"parameters" => entries}] when is_list(entries) ->
          Enum.find(entries, &(&1["name"] == parameter.name))

        _ ->
          nil
      end

    receiver = language == :python and call_kind in [:method, :attr, :set_attr] and index == 0

    kind =
      if language == :rust or receiver,
        do: "positional_only",
        else: (signature && signature["kind"]) || "positional_only"

    passing =
      cond do
        receiver -> "receiver"
        kind == "positional_only" -> "positional"
        kind in ["positional_or_keyword", "keyword_only"] -> "keyword"
        true -> raise ArgumentError, "unsupported resolved parameter kind"
      end

    default = if signature, do: signature["default"], else: nil

    default =
      default || %{"status" => if(parameter.required, do: "missing", else: "present_unknown")}

    unless default["status"] in ["missing", "present_unknown", "literal"],
      do: raise(ArgumentError, "invalid default evidence")

    mode =
      Map.get(
        parameter,
        :mode,
        if(match?(%{"handle" => _}, parameter.type), do: "borrow", else: "copy")
      )

    parameter
    |> Map.merge(%{
      kind: kind,
      passing: passing,
      mode: mode,
      nullable: Map.get(parameter, :nullable, match?(%{"option" => _}, parameter.type)),
      default: default
    })
  end

  defp conversion_losses(parameters, output) do
    types = [output | Enum.map(parameters, & &1.type)]
    dynamic = Enum.any?(types, &contains_type?(&1, "dynamic"))
    float32 = Enum.any?(types, &contains_type?(&1, "f32"))

    if(dynamic,
      do: [
        %{
          projection: "bounded_dynamic",
          integers: "signed64",
          floats: "finite_binary64",
          tuple: "list",
          bytearray: "bytes",
          map: "unordered_string_keys"
        }
      ],
      else: []
    ) ++
      if float32,
        do: [
          %{
            projection: "f32",
            rounding: "nearest_ties_even",
            signed_zero: "preserve",
            underflow: "permit",
            nonfinite: "refuse"
          }
        ],
        else: []
  end

  defp contains_type?(type, target) when type == target, do: true

  defp contains_type?(type, target) when is_map(type),
    do: Enum.any?(Map.values(type), &contains_type?(&1, target))

  defp contains_type?(type, target) when is_list(type),
    do: Enum.any?(type, &contains_type?(&1, target))

  defp contains_type?(_, _), do: false

  def linked_projection(ir, name, source, evidence, doc) do
    %{
      ir: ir,
      name: name,
      source: source,
      evidence: evidence,
      doc: doc,
      arity: 1 + Enum.count(ir.semantic.parameters, & &1.required)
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

  defp supported_mapping?(%{kind: :call} = ir, semantic)
       when semantic == %{input: :utf8, output: :utf8, effects: :none} do
    ir.language == :python or
      match?(%{language: :rust, lowering: %LoweringPlan{args: ["String"], result: "String"}}, ir)
  end

  defp supported_mapping?(_, _), do: false

  def binding_index(rows) do
    Map.new(rows, fn row ->
      ids = identity(row.ir)

      {%{"operation_id" => ids.operation_id, "interface_hash" => ids.interface_id},
       ids.binding_id}
    end)
  end

  def python(symbol, origin) do
    shapes =
      case symbol.signatures do
        :unknown ->
          :bounded_dynamic

        variants ->
          Enum.map(variants, fn sig ->
            {parameters(sig), sig.returns}
          end)
          |> Enum.sort_by(&Identity.sort_key/1)
      end

    receiver = symbol.kind in [:method, :attr, :set_attr]

    lowering = %LoweringPlan{
      abi: "snakebridge.python/2",
      module: symbol.route["module"],
      path: if(receiver, do: [List.last(symbol.route["path"])], else: symbol.route["path"]),
      receiver: receiver
    }

    %__MODULE__{
      language: :python,
      origin: Identity.origin(:python, origin, symbol.route["module"]),
      canonical_item: symbol.origin || symbol.identity,
      item: symbol.identity,
      public_route: symbol.identity,
      projection: "direct",
      abi: lowering.abi,
      kind: symbol.kind,
      receiver: if(receiver, do: %{kind: symbol.kind}, else: nil),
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
      lowering: lowering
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

    lowering = %LoweringPlan{
      abi: "snakebridge.rust/1",
      path: row.path,
      args: row.args,
      result: row.result
    }

    %__MODULE__{
      language: :rust,
      origin: Identity.origin(:rust, origin, dependency_alias),
      canonical_item: row.path,
      item: item,
      public_route: row.path,
      projection: "direct",
      abi: lowering.abi,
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
      lowering: lowering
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
      eligibility: to_string(ir.eligibility),
      overload_policy: public_data(ir.overload_policy),
      loss_reasons: Enum.map(ir.loss_reasons, &DiscoveryIR.CaptureLoss.to_map/1),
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
