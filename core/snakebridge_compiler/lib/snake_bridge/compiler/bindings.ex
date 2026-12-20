defmodule SnakeBridge.Compiler.Bindings do
  @moduledoc """
  Offline build entry. Each frontend owns its ABI and selection rules.
  Guest artifacts are data for explicit build tooling, never runtime effects.
  """
  alias SnakeBridge.Compiler

  def generate(:python, observation, selections, opts) do
    opts = if is_binary(observation["library_origin"]), do: Keyword.put_new(opts, :library_origin, observation["library_origin"]), else: opts
    with {:ok, symbols} <- Compiler.normalize(observation),
         {:ok, plan} <- Compiler.plan(symbols, selections, opts),
         do: emit_python_plan(plan)
  end

  def generate(:rust, observation, selections, opts),
    do: Compiler.Rust.generate(observation, selections, opts)

  def generate(_, _, _, _), do: {:error, :unsupported_frontend}

  def emit_python(module, rows, evidence_id) do
    with {:ok, plan} <- Compiler.planned_python(rows, namespace: module, input_identity: evidence_id),
      do: emit_python_plan(plan)
  end

  def emit_python_plan(plan) do
    with {:ok, artifacts} <- Compiler.emit(plan) do
      id = Compiler.generation_id(plan)
      exports = for b <- plan.bindings do
        %{name: b.name, operation_id: b.descriptor.operation_id, interface_id: b.descriptor.interface_id,
          kind: to_string(b.descriptor.kind), module: b.descriptor.module,
          path: b.descriptor.path, receiver: b.receiver?}
      end
      table = %{schema: "snakebridge.python.exports/1", generation_id: id, exports: exports}
      guest = %{path: "exports_#{id}.json", source: JSON.encode!(table)}
      {:ok, %{generation_id: id, interfaces: Compiler.interfaces(plan), elixir: artifacts, guest: [guest]}}
    end
  end
end
