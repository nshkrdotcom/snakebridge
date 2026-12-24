defmodule SnakeBridge.Authority do
  @moduledoc """
  Install only host-approved release modules. Metadata and guest exports are
  sibling projections of the reviewed plan. Neither is a grant or an attestation.
  Installation is local to the selected executor, never a runtime lookup by name.
  """
  @behaviour Snakepit.Core.Definition
  alias Snakepit.Core.{Catalog, Definition, Error, Operation}
  alias SnakeBridge.{Python, Rust}

  def catalog(pin, deployment_id, modules) when is_list(modules) do
    definitions =
      for module <- modules, row <- module.__snakebridge_definitions__() do
        %Definition{
          ref: row.ref,
          binding_id: row.binding_id,
          adapter: __MODULE__,
          spec: row.spec,
          result: result(row.spec)
        }
      end

    Catalog.new(pin, deployment_id, definitions)
  end

  defp result(%{shared: true}), do: :copy
  defp result(%{native: %{abi: "snakebridge.rust/1"}}), do: :copy
  # General Python calls choose copy or scoped reference per invocation.
  defp result(_), do: :dynamic

  @impl true
  def lower(%Definition{spec: %{shared: true} = spec} = d, [text], false) when is_binary(text) do
    # First explicit mapping only. A new shape needs a qualified conversion in
    # both directions. Never reuse a direct language shape by guessing.
    case {String.valid?(text), spec} do
      {false, _} ->
        {:error, Error.new(:invalid_semantic_input)}

      {true, %{contract: %{input: :utf8, output: :utf8, effects: :none}, native: %{abi: 2}}} ->
        native(d, %{"args" => [text], "kwargs" => [], "result_policy" => "copy"}, false)

      {true, %{contract: %{input: :utf8, output: :utf8, effects: :none}}} ->
        native(d, [text], false)

      _ ->
        {:error, Error.new(:unqualified_mapping)}
    end
  end

  def lower(%Definition{spec: %{shared: false}} = d, input, scoped), do: native(d, input, scoped)
  def lower(_, _, _), do: {:error, Error.new(:invalid_semantic_input)}

  defp native(
         %Definition{ref: ref, spec: %{native: %{abi: 2} = desc}},
         %{"args" => args, "kwargs" => pairs, "result_policy" => mode} = input,
         scoped
       )
       when map_size(input) == 3 and is_list(args) and is_list(pairs) and
              mode in ["copy", "strict_copy", "ref"] do
    with true <- mode != "ref" or scoped,
         {:ok, %Operation{ref: ^ref} = op} <- Python.lower(desc, args, pairs) do
      {:ok, %{op | payload: Map.put(op.payload, "result_policy", %{"mode" => mode})}}
    else
      _ -> {:error, Error.new(:invalid_python_operation)}
    end
  end

  defp native(
         %Definition{ref: ref, spec: %{native: %{abi: "snakebridge.rust/1"} = desc}},
         args,
         false
       )
       when is_list(args) do
    with {:ok, %Operation{ref: ^ref} = op, nil} <-
           Rust.lower(%{scoped?: false, result_policy: :copy}, desc, args, %{}) do
      {:ok, op}
    else
      _ -> {:error, Error.new(:unsupported_rust_call)}
    end
  end

  defp native(_, _, _), do: {:error, Error.new(:invalid_semantic_input)}

  @impl true
  def validate_result(%Definition{spec: %{shared: true}}, value),
    do: if(is_binary(value) and String.valid?(value), do: :ok, else: :error)

  def validate_result(%Definition{spec: %{native: %{abi: 2} = desc}}, value),
    do: Python.validate_result(value, desc)

  def validate_result(%Definition{spec: %{native: %{abi: "snakebridge.rust/1"} = desc}}, value),
    do: Rust.validate_result(value, desc)

  def validate_result(_, _), do: :error
end
