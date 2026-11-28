defmodule SnakeBridge.Compiler.IR do
  @moduledoc "Common compiler vocabulary. Only explicitly selected dialects interpret their own extensions."

  @type identity :: [String.t(), ...]
  @type provenance :: %{
          required(:source) => String.t(),
          optional(:revision) => String.t(),
          optional(:location) => String.t()
        }
  @type extensions :: %{optional(String.t()) => {pos_integer(), term()}}
  @type scalar :: :null | :boolean | :integer | :float | :text | :bytes
  @type value_type ::
          :unknown
          | scalar()
          | {:sequence, value_type()}
          | {:map, value_type(), value_type()}
          | {:record, [{String.t(), value_type()}]}
          | {:union, [value_type(), ...]}
          | {:opaque, identity()}
          | {:callable, [value_type()], value_type()}
          | {:extension, String.t(), pos_integer(), term()}
  @type effect :: :reads | :writes | :external | :nondeterministic
  @type resource :: :unknown | :copied | {:owned | :borrowed, :call | :scope | :worker}
  @type activity :: :unknown | :sync | :async | :stream
  @type literal :: nil | boolean() | integer() | float() | String.t()

  def identifier?(name), do: is_binary(name) and byte_size(name) in 1..256 and String.valid?(name)

  def identity?(path) when is_list(path),
    do: bounded?(path, 32) and path != [] and Enum.all?(path, &identifier?/1)

  def identity?(_), do: false

  def provenance?(%{source: source} = data) do
    identifier?(source) and
      Enum.all?(data, fn {key, value} ->
        key in [:source, :revision, :location] and is_binary(value) and
          byte_size(value) in 1..4096 and String.valid?(value)
      end)
  end

  def provenance?(_), do: false

  def bounded?([], _), do: true
  def bounded?([_ | tail], limit) when limit > 0, do: bounded?(tail, limit - 1)
  def bounded?(_, _), do: false

  @doc "Validate a semantic type, delegating only owned extension payloads to the frontend."
  def validate_type(type, frontend), do: validate_type(type, frontend, 0)
  defp validate_type(_, _, depth) when depth > 24, do: {:error, :ir_type_depth}

  defp validate_type(t, _, _)
       when t in [:unknown, :null, :boolean, :integer, :float, :text, :bytes], do: :ok

  defp validate_type({:sequence, t}, f, d), do: validate_type(t, f, d + 1)
  defp validate_type({:map, k, v}, f, d), do: validate_types([k, v], f, d)

  defp validate_type({:opaque, path}, _, _),
    do: if(identity?(path), do: :ok, else: {:error, :invalid_ir_type})

  defp validate_type({:union, [_ | _] = alternatives}, f, d),
    do: validate_types(alternatives, f, d)

  defp validate_type({:callable, inputs, output}, f, d) when is_list(inputs) do
    with :ok <- validate_types(inputs, f, d), do: validate_type(output, f, d + 1)
  end

  defp validate_type({:record, fields}, f, d) when is_list(fields) do
    if bounded?(fields, 128) and
         Enum.all?(fields, fn
           {name, _} -> identifier?(name)
           _ -> false
         end) do
      {names, types} = Enum.unzip(fields)

      if length(Enum.uniq(names)) == length(names),
        do: validate_types(types, f, d),
        else: {:error, :invalid_ir_type}
    else
      {:error, :invalid_ir_type}
    end
  end

  defp validate_type({:extension, ns, version, payload}, frontend, _)
       when is_binary(ns) and is_integer(version) and version > 0 do
    frontend.type_extension(ns, version, payload)
  end

  defp validate_type(_, _, _), do: {:error, :invalid_ir_type}

  defp validate_types(types, f, d) do
    if bounded?(types, 128),
      do: check_all(types, &validate_type(&1, f, d + 1)),
      else: {:error, :ir_type_limit}
  end

  def check_all(items, check) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case check.(item) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end

defmodule SnakeBridge.Compiler.IR.Parameter do
  @moduledoc """
  Omission, a present opaque default, and an observed literal are distinct.
  Dialect extensions describe binding rules, such as a Python keyword-only
  parameter. A recorded default is documentation and never evaluated here.
  """
  alias SnakeBridge.Compiler.IR
  @enforce_keys [:name]
  defstruct [:name, type: :unknown, default: :missing, extensions: %{}]

  @type t :: %__MODULE__{
          name: String.t(),
          type: IR.value_type(),
          default: :missing | :present_unknown | {:known, IR.literal()},
          extensions: IR.extensions()
        }
end

defmodule SnakeBridge.Compiler.IR.Signature do
  @moduledoc """
  One observed alternative. Shape and annotation evidence can have different
  origins. An unknown parameter list does not mean zero parameters.
  """
  alias SnakeBridge.Compiler.IR
  @enforce_keys [:provenance]
  defstruct [:provenance, :annotations_from, parameters: :unknown, returns: :unknown]

  @type t :: %__MODULE__{
          provenance: IR.provenance(),
          annotations_from: nil | IR.provenance(),
          parameters: :unknown | [IR.Parameter.t()],
          returns: IR.value_type()
        }
end

defmodule SnakeBridge.Compiler.IR.Symbol do
  @moduledoc """
  Qualified export and its unknown shape or observed disjoint alternatives.
  Signatures are the sole source of parameter and return facts. Effect,
  resource and asynchronous observations stay in the compiler. Caller
  authorization and retry rules stay in the execution contract.
  """
  alias SnakeBridge.Compiler.IR
  @enforce_keys [:identity, :provenance, :extensions]
  defstruct [
    :identity,
    :provenance,
    :extensions,
    :doc,
    signatures: :unknown,
    effects: :unknown,
    resource: :unknown,
    async: :unknown
  ]

  @type t :: %__MODULE__{
          identity: IR.identity(),
          provenance: IR.provenance(),
          extensions: IR.extensions(),
          doc: nil | String.t(),
          signatures: :unknown | [IR.Signature.t(), ...],
          effects: :unknown | [IR.effect()],
          resource: IR.resource(),
          async: IR.activity()
        }

  def validate(%__MODULE__{} = s, frontend) do
    with true <- IR.identity?(s.identity) and IR.provenance?(s.provenance),
         true <- s.async in [:unknown, :sync, :async, :stream] and resource?(s.resource),
         true <-
           s.effects == :unknown or
             (is_list(s.effects) and IR.bounded?(s.effects, 16) and
                Enum.all?(s.effects, &(&1 in [:reads, :writes, :external, :nondeterministic]))),
         :ok <- signatures(s.signatures, frontend) do
      :ok
    else
      false -> {:error, :invalid_symbol_facts}
      {:error, _} = e -> e
    end
  end

  defp resource?(r) when r in [:unknown, :copied], do: true

  defp resource?({kind, lifetime}),
    do: kind in [:owned, :borrowed] and lifetime in [:call, :scope, :worker]

  defp resource?(_), do: false

  defp signatures(:unknown, _f), do: :ok

  defp signatures([_ | _] = signatures, f) do
    if IR.bounded?(signatures, 64),
      do: IR.check_all(signatures, &signature(&1, f)),
      else: {:error, :signature_limit}
  end

  defp signatures(_, _), do: {:error, :invalid_signatures}

  defp signature(%IR.Signature{} = sig, frontend) do
    with true <-
           IR.provenance?(sig.provenance) and
             (is_nil(sig.annotations_from) or IR.provenance?(sig.annotations_from)),
         :ok <- parameters(sig.parameters, frontend) do
      IR.validate_type(sig.returns, frontend)
    else
      false -> {:error, :invalid_signature_provenance}
      {:error, _} = e -> e
    end
  end

  defp signature(_, _), do: {:error, :invalid_signature}

  defp parameters(:unknown, _), do: :ok

  defp parameters(params, f) when is_list(params) do
    if IR.bounded?(params, 256),
      do: IR.check_all(params, &parameter(&1, f)),
      else: {:error, :parameter_limit}
  end

  defp parameters(_, _), do: {:error, :invalid_parameters}

  defp parameter(%IR.Parameter{} = p, frontend) do
    if IR.identifier?(p.name) and default?(p.default) and is_map(p.extensions),
      do: IR.validate_type(p.type, frontend),
      else: {:error, :invalid_parameter}
  end

  defp parameter(_, _), do: {:error, :invalid_parameter}

  defp default?(d) when d in [:missing, :present_unknown], do: true
  defp default?({:known, v}) when is_nil(v) or is_boolean(v) or is_number(v), do: true
  defp default?({:known, v}) when is_binary(v), do: byte_size(v) <= 4096 and String.valid?(v)
  defp default?(_), do: false
end

defmodule SnakeBridge.Compiler.Plan do
  @moduledoc "Selected clauses retain their original symbol and one public arity each."
  @enforce_keys [:bindings, :exports, :frontend]
  defstruct @enforce_keys

  @type binding :: %{
          required(:name) => atom(),
          required(:arity) => 0..255,
          required(:symbol) => SnakeBridge.Compiler.IR.Symbol.t(),
          optional(atom()) => term()
        }
  @type t :: %__MODULE__{bindings: [binding()], exports: [{atom(), 0..255}], frontend: module()}
end
