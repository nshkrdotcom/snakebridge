defmodule SnakeBridge.Linked do
  @moduledoc "Operations exposed by the linked guest profile."
  @behaviour Snakepit.Core.Definition
  alias Snakepit.Core.{Error, Handle, Operation, Value.Bytes}
  @impl true
  def lower(%{spec: spec, ref: ref}, arg, scoped) do
    if supported?(spec) and valid(spec["input"], arg) and
         (scoped or "handle" not in [spec["input"], spec["output"]]) do
      {:ok, %Operation{ref: ref, namespace: spec["language"], name: spec["name"], payload: arg}}
    else
      {:error, Error.new(:invalid_arguments)}
    end
  end

  @impl true
  def validate_result(%{spec: spec}, v),
    do: if(supported?(spec) and valid(spec["output"], v), do: :ok, else: :error)

  defp supported?(spec) do
    types = ~w(i64 boolean float bytes string list handle)

    spec["input"] in types and spec["output"] in types and
      not (spec["input"] == "handle" and spec["output"] == "handle")
  end

  defp valid("i64", v),
    do: is_integer(v) and v in -9_223_372_036_854_775_808..9_223_372_036_854_775_807

  defp valid("handle", %Handle{kind: "buffer"} = handle),
    do: Handle.validate(handle) == :ok

  defp valid("boolean", v), do: is_boolean(v)
  defp valid("float", v), do: is_float(v)
  defp valid("bytes", %Bytes{data: data}), do: is_binary(data)
  defp valid("string", v), do: is_binary(v) and String.valid?(v)
  defp valid("list", v), do: is_list(v) and Enum.all?(v, &valid("i64", &1))
  defp valid(_, _), do: false
end
