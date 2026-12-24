defmodule SnakeBridge.Compiler.Parameter do
  @moduledoc "A recorded parameter. Defaults describe omission; they are never evaluated."
  @enforce_keys [:name, :kind]
  defstruct [:name, :kind, type: "unknown", default: :missing]

  @type t :: %__MODULE__{
          name: String.t(),
          kind: atom(),
          type: term(),
          default: :missing | :present_unknown | {:literal, term()}
        }
end

defmodule SnakeBridge.Compiler.Signature do
  @moduledoc "One signature alternative, with separate shape and annotation evidence."
  @enforce_keys [:provenance, :parameters]
  defstruct [:provenance, :parameters, :annotations_from, returns: "unknown"]

  @type t :: %__MODULE__{
          provenance: map(),
          parameters: :unknown | [SnakeBridge.Compiler.Parameter.t()],
          annotations_from: nil | map(),
          returns: term()
        }
end

defmodule SnakeBridge.Compiler.Symbol do
  @moduledoc "A public Python lookup route and its recorded semantic facts."
  @enforce_keys [:identity, :kind, :provenance, :signatures]
  defstruct [
    :identity,
    :kind,
    :provenance,
    :signatures,
    :doc,
    :route,
    availability: :observed,
    effects: :unknown,
    resource: :unknown,
    activity: :unknown,
    origin: nil
  ]

  @type t :: %__MODULE__{
          identity: [String.t()],
          route: map() | nil,
          kind: atom(),
          provenance: map(),
          signatures: :unknown | [SnakeBridge.Compiler.Signature.t()],
          doc: nil | String.t(),
          availability: :observed | :stub_only | :missing | :import_error | :inspection_error,
          effects: term(),
          resource: term(),
          activity: term(),
          origin: term()
        }
end

defmodule SnakeBridge.Compiler.Observation do
  @moduledoc """
  Bounded, pure ingress for `snakebridge.observation/2` maps. This module does
  not acquire observations, decode files, import Python or load a runtime.

  Parameter shapes already describe the public callable after descriptor
  binding. The observer records how that binding was obtained. No parameter
  is removed because its name happens to be `self` or `cls`.
  """
  alias SnakeBridge.Compiler.{Parameter, Signature, Symbol}

  @kinds %{
    "call" => :call,
    "construct" => :construct,
    "method" => :method,
    "class_method" => :class_method,
    "static_method" => :static_method,
    "get" => :get,
    "attr" => :attr,
    "set_attr" => :set_attr
  }
  @parameters %{
    "positional_only" => :positional_only,
    "positional_or_keyword" => :positional_or_keyword,
    "var_positional" => :var_positional,
    "keyword_only" => :keyword_only,
    "var_keyword" => :var_keyword
  }
  @scalars ["unknown", "null", "boolean", "integer", "float", "text", "bytes"]

  def normalize(%{"schema" => schema, "symbols" => symbols} = raw)
      when schema == "snakebridge.observation/2" do
    with true <-
           bounded_list?(symbols, 4096) and bounded_list?(Map.get(raw, "failures", []), 4096),
         {:ok, _environment} <- environment(raw),
         {:ok, values} <- collect(symbols, &symbol/1),
         {:ok, failed} <- collect(Map.get(raw, "failures", []), &failure/1),
         values = values ++ failed,
         :ok <- unique(values, & &1.identity, :duplicate_observation) do
      {:ok, values}
    else
      false -> {:error, :observation_limit}
      {:error, _} = error -> error
    end
  end

  def normalize(_), do: {:error, :unsupported_observation_schema}

  def environment(raw) when is_map(raw),
    do: SnakeBridge.Compiler.Environment.normalize(Map.get(raw, "environment", "unknown"))

  def environment(_), do: {:error, :invalid_environment}

  def identifier?(value),
    do: is_binary(value) and byte_size(value) in 1..1024 and String.valid?(value)

  def identity?(value),
    do: bounded_list?(value, 32) and value != [] and Enum.all?(value, &identifier?/1)

  def route?(%{"module" => module, "path" => path} = route, identity) do
    map_size(route) == 2 and identifier?(module) and identity?(path) and
      length(path) <= 31 and identity == [module | path]
  end

  def route?(_, _), do: false

  def bounded_list?([], _limit), do: true
  def bounded_list?([_ | tail], limit) when limit > 0, do: bounded_list?(tail, limit - 1)
  def bounded_list?(_, _), do: false

  def collect(items, fun) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      error -> error
    end
  end

  defp failure(%{"identity" => identity} = raw) do
    if identity?(identity) and length(identity) >= 2 do
      availability =
        case Map.get(raw, "availability") do
          "missing" -> :missing
          "import_error" -> :import_error
          _ -> :inspection_error
        end

      {:ok,
       %Symbol{
         identity: identity,
         kind: nil,
         signatures: :unknown,
         provenance: %{"source" => "inspection"},
         availability: availability
       }}
    else
      {:error, :invalid_observation_failure}
    end
  end

  defp failure(_), do: {:error, :invalid_observation_failure}

  defp symbol(%{"identity" => identity, "kind" => kind, "provenance" => provenance} = raw) do
    with true <- identity?(identity) and length(identity) >= 2,
         true <- route?(Map.get(raw, "route"), identity),
         {:ok, operation} <- Map.fetch(@kinds, kind),
         true <- provenance?(provenance),
         {:ok, signatures} <- signatures(Map.get(raw, "signatures", "unknown")),
         true <- doc?(Map.get(raw, "doc")),
         true <- Map.get(raw, "availability", "observed") in ["observed", "stub_only"],
         true <- facts?(raw) do
      {:ok,
       %Symbol{
         identity: identity,
         route: raw["route"],
         kind: operation,
         provenance: provenance,
         signatures: signatures,
         doc: Map.get(raw, "doc"),
         availability:
           if(Map.get(raw, "availability") == "stub_only", do: :stub_only, else: :observed),
         origin: Map.get(raw, "origin"),
         effects: Map.get(raw, "effects", :unknown),
         resource: Map.get(raw, "resource", :unknown),
         activity: Map.get(raw, "activity", :unknown)
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, {:invalid_observation, identity}}
    end
  end

  defp symbol(_), do: {:error, :invalid_observation}

  defp signatures("unknown"), do: {:ok, :unknown}

  defp signatures(values) do
    if bounded_list?(values, 64) and values != [],
      do: collect(values, &signature/1),
      else: {:error, :invalid_signatures}
  end

  defp signature(%{"provenance" => provenance} = raw) do
    with true <- provenance?(provenance),
         true <- is_nil(raw["annotations_from"]) or provenance?(raw["annotations_from"]),
         {:ok, parameters} <- parameters(Map.get(raw, "parameters", "unknown")),
         true <- type?(Map.get(raw, "returns", "unknown"), 0) do
      {:ok,
       %Signature{
         provenance: provenance,
         parameters: parameters,
         annotations_from: raw["annotations_from"],
         returns: Map.get(raw, "returns", "unknown")
       }}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_signature}
    end
  end

  defp signature(_), do: {:error, :invalid_signature}

  defp parameters("unknown"), do: {:ok, :unknown}

  defp parameters(raw) do
    with true <- bounded_list?(raw, 256),
         {:ok, values} <- collect(raw, &parameter/1),
         :ok <- parameter_shape(values) do
      {:ok, values}
    else
      false -> {:error, :parameter_limit}
      {:error, _} = error -> error
    end
  end

  defp parameter(%{"name" => name, "kind" => kind} = raw) do
    with true <- identifier?(name),
         {:ok, binding} <- Map.fetch(@parameters, kind),
         {:ok, default} <- default(Map.get(raw, "default", %{"status" => "missing"})),
         true <- type?(Map.get(raw, "type", "unknown"), 0) do
      {:ok,
       %Parameter{
         name: name,
         kind: binding,
         default: default,
         type: Map.get(raw, "type", "unknown")
       }}
    else
      _ -> {:error, :invalid_parameter}
    end
  end

  defp parameter(_), do: {:error, :invalid_parameter}

  defp default(%{"status" => "missing"} = value) when map_size(value) == 1, do: {:ok, :missing}

  defp default(%{"status" => "present_unknown"} = value) when map_size(value) == 1,
    do: {:ok, :present_unknown}

  defp default(%{"status" => "literal", "value" => value} = raw) when map_size(raw) == 2 do
    if literal?(value, 0), do: {:ok, {:literal, value}}, else: {:error, :invalid_default}
  end

  defp default(_), do: {:error, :invalid_default}

  defp parameter_shape(params) do
    ranks = %{
      positional_only: 0,
      positional_or_keyword: 1,
      var_positional: 2,
      keyword_only: 3,
      var_keyword: 4
    }

    order = Enum.map(params, &Map.fetch!(ranks, &1.kind))
    positional = Enum.filter(params, &(&1.kind in [:positional_only, :positional_or_keyword]))

    late_required =
      positional
      |> Enum.drop_while(&(&1.default == :missing))
      |> Enum.any?(&(&1.default == :missing))

    invalid_variadic =
      Enum.any?(params, &(&1.kind in [:var_positional, :var_keyword] and &1.default != :missing))

    repeated_variadic =
      Enum.any?([:var_positional, :var_keyword], fn kind ->
        Enum.count(params, &(&1.kind == kind)) > 1
      end)

    duplicate_names = params |> Enum.map(& &1.name) |> Enum.uniq() |> length() != length(params)

    if order == Enum.sort(order) and not late_required and not invalid_variadic and
         not repeated_variadic and not duplicate_names,
       do: :ok,
       else: {:error, {:invalid_parameter_shape, Enum.map(params, & &1.name)}}
  end

  defp provenance?(%{"source" => source} = value) do
    identifier?(source) and map_size(value) <= 8 and
      Enum.all?(value, fn {key, item} ->
        identifier?(key) and is_binary(item) and byte_size(item) <= 4096 and String.valid?(item)
      end)
  end

  defp provenance?(_), do: false
  defp doc?(nil), do: true
  defp doc?(value), do: is_binary(value) and byte_size(value) <= 262_144 and String.valid?(value)

  defp facts?(raw) do
    (is_nil(raw["origin"]) or identity?(raw["origin"])) and
      Map.get(raw, "activity", :unknown) in [:unknown, "unknown", "sync", "async", "stream"] and
      Map.get(raw, "resource", :unknown) in [:unknown, "unknown", "copied", "scope_owned"] and
      case Map.get(raw, "effects", :unknown) do
        value when value in [:unknown, "unknown"] ->
          true

        values ->
          bounded_list?(values, 16) and
            Enum.all?(values, &(&1 in ["reads", "writes", "external", "nondeterministic"]))
      end
  end

  defp type?(_value, depth) when depth > 24, do: false
  defp type?(value, _depth) when value in @scalars, do: true
  defp type?(%{"kind" => "sequence", "element" => value}, depth), do: type?(value, depth + 1)

  defp type?(%{"kind" => "map", "key" => key, "value" => value}, depth),
    do: type?(key, depth + 1) and type?(value, depth + 1)

  defp type?(%{"kind" => "opaque", "identity" => identity}, _depth), do: identity?(identity)

  defp type?(%{"kind" => "union", "alternatives" => values}, depth),
    do: bounded_list?(values, 64) and values != [] and Enum.all?(values, &type?(&1, depth + 1))

  defp type?(%{"kind" => "callable", "inputs" => inputs, "output" => output}, depth),
    do:
      bounded_list?(inputs, 64) and Enum.all?(inputs, &type?(&1, depth + 1)) and
        type?(output, depth + 1)

  defp type?(%{"kind" => "python", "identity" => identity}, _depth), do: identity?(identity)
  defp type?(_, _), do: false

  defp literal?(_value, depth) when depth > 16, do: false

  defp literal?(value, _depth) when is_nil(value) or is_boolean(value) or is_number(value),
    do: true

  defp literal?(value, _depth) when is_binary(value),
    do: byte_size(value) <= 4096 and String.valid?(value)

  defp literal?(value, depth) when is_list(value),
    do: bounded_list?(value, 128) and Enum.all?(value, &literal?(&1, depth + 1))

  defp literal?(value, depth) when is_map(value) and not is_struct(value),
    do:
      map_size(value) <= 128 and
        Enum.all?(value, fn {k, v} ->
          is_binary(k) and literal?(k, depth + 1) and literal?(v, depth + 1)
        end)

  defp literal?(_, _), do: false

  defp unique(values, key, code) do
    Enum.reduce_while(values, MapSet.new(), fn value, seen ->
      item = key.(value)

      if MapSet.member?(seen, item),
        do: {:halt, {:error, {code, item}}},
        else: {:cont, MapSet.put(seen, item)}
    end)
    |> case do
      {:error, _} = error -> error
      _ -> :ok
    end
  end
end
