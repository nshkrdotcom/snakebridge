defmodule SnakeBridge.Compiler.Environment do
  @moduledoc """
  Pure validation of recorded interpreter, module and optional manifest evidence.
  Unknown evidence stays unknown. No local interpreter, module, file or package
  installer is consulted. This is provenance, not a runtime compatibility claim.
  """
  alias SnakeBridge.Compiler.Observation

  def normalize("unknown"), do: {:ok, "unknown"}

  def normalize(%{"schema" => "snakebridge.environment/1"} = value) do
    valid =
      keys?(value, ~w(schema observer python modules manifest_sha256 stubs)) and
        observer?(value["observer"]) and python?(value["python"]) and modules?(value["modules"]) and
        digest?(value["manifest_sha256"]) and value["stubs"] in ["not_observed", "observed"]

    if valid, do: {:ok, value}, else: {:error, :invalid_environment}
  end

  def normalize(_), do: {:error, :invalid_environment}

  defp observer?(value) do
    keys?(value, ~w(name version content_sha256)) and label?(value["name"]) and
      label?(value["version"]) and digest?(value["content_sha256"])
  end

  defp python?(value) do
    keys?(value, ~w(implementation version cache_tag platform soabi)) and
      Enum.all?(value, fn {_key, item} -> label?(item) end)
  end

  defp modules?(values) do
    Observation.bounded_list?(values, 257) and values != [] and
      Enum.all?(values, fn value ->
        keys?(value, ~w(identity origin content_sha256)) and
          match?([_], value["identity"]) and Observation.identity?(value["identity"]) and
          value["origin"] in ["file", "native", "built-in", "frozen", "unknown"] and
          digest?(value["content_sha256"])
      end) and Enum.uniq_by(values, & &1["identity"]) == values
  end

  defp label?(value),
    do: is_binary(value) and byte_size(value) in 1..1024 and String.valid?(value)

  defp digest?("unknown"), do: true
  defp digest?(value), do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp keys?(value, keys),
    do: is_map(value) and not is_struct(value) and Enum.sort(Map.keys(value)) == Enum.sort(keys)
end
