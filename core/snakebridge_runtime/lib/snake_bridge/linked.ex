defmodule SnakeBridge.Linked do
  @behaviour Snakepit.Core.Definition
  alias Snakepit.Core.{Operation, Error, Value.Bytes}
  @impl true
  def lower(%{spec: spec, ref: ref}, arg, scoped) do
    if valid(spec["input"], arg) and (scoped or "handle" not in [spec["input"], spec["output"]]) do
      {:ok, %Operation{ref: ref, namespace: spec["language"], name: spec["name"], payload: arg}}
    else
      {:error, Error.new(:invalid_arguments)}
    end
  end

  @impl true
  def validate_result(%{spec: spec}, v), do: if(valid(spec["output"], v), do: :ok, else: :error)

  defp valid("i64", v),
    do: is_integer(v) and v in -9_223_372_036_854_775_808..9_223_372_036_854_775_807

  defp valid("handle", %Snakepit.Core.Handle{kind: "buffer"}), do: true
  defp valid("boolean", v), do: is_boolean(v)
  defp valid("float", v), do: is_float(v)
  defp valid("bytes", %Bytes{}), do: true
  defp valid("string", v), do: is_binary(v)
  defp valid("list", v), do: is_list(v) and Enum.all?(v, &valid("i64", &1))
  defp valid(_, _), do: false
end
