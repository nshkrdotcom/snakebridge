defmodule SnakeBridge.Compiler.Bindings do
  @moduledoc """
  Offline build entry. Each frontend owns its ABI and selection rules.
  Guest artifacts are data for explicit build tooling, never runtime effects.
  """
  alias SnakeBridge.Compiler

  def generate(:python, observation, selections, opts) do
    origin = Keyword.get(opts, :library_origin, observation["library_origin"])

    with :ok <- Compiler.Identity.reconcile_origin(observation["library_origin"], origin),
         opts = Keyword.put(opts, :library_origin, origin),
         {:ok, symbols} <- Compiler.normalize(observation),
         {:ok, plan} <- Compiler.plan(symbols, selections, opts),
         do: emit_python_plan(plan)
  end

  def generate(:rust, observation, selections, opts),
    do: Compiler.Rust.generate(observation, selections, opts)

  def generate(_, _, _, _), do: {:error, :unsupported_frontend}

  def emit_python(module, rows, evidence_id) do
    with {:ok, plan} <-
           Compiler.planned_python(rows, namespace: module, input_identity: evidence_id),
         do: emit_python_plan(plan)
  end

  def emit_python_plan(plan) do
    with {:ok, artifacts} <- Compiler.emit(plan) do
      id = Compiler.generation_id(plan)

      exports =
        for b <- plan.bindings do
          descriptor = Compiler.python_descriptor(b.ir)

          %{
            name: b.name,
            operation_id: descriptor.operation_id,
            interface_id: descriptor.interface_id,
            binding_id: descriptor.binding_id,
            kind: to_string(descriptor.kind),
            module: descriptor.module,
            path: descriptor.path,
            receiver: b.receiver?
          }
        end

      table = %{schema: "snakebridge.python.exports/2", generation_id: id, exports: exports}
      guest = %{path: "exports_#{id}.json", source: JSON.encode!(table)}

      {:ok,
       %{
         generation_id: id,
         interfaces: Compiler.interfaces(plan),
         bindings: Compiler.bindings(plan),
         elixir: artifacts,
         guest: [guest]
       }}
    end
  end
end
