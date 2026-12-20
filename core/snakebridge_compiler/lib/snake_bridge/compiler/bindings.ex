defmodule SnakeBridge.Compiler.Bindings do
  @moduledoc """
  Offline build entry. Each frontend owns its ABI and selection rules.
  Guest artifacts are data for explicit build tooling, never runtime effects.
  """
  alias SnakeBridge.Compiler

  def generate(:python, observation, selections, opts) do
    with {:ok, symbols} <- Compiler.normalize(observation),
         {:ok, plan} <- Compiler.plan(symbols, selections, opts),
         {:ok, artifacts} <- Compiler.emit(plan) do
      id = Compiler.generation_id(plan)
      exports = for b <- plan.bindings do
        %{name: b.name, kind: to_string(b.descriptor.kind), module: b.descriptor.module,
          path: b.descriptor.path, receiver: b.receiver?}
      end
      table = %{schema: "snakebridge.python.exports/1", interface: id, exports: exports}
      guest = %{path: "exports_#{id}.json", source: JSON.encode!(table)}
      {:ok, %{interface: id, elixir: artifacts, guest: [guest]}}
    end
  end

  def generate(:rust, observation, selections, opts),
    do: Compiler.Rust.generate(observation, selections, opts)

  def generate(_, _, _, _), do: {:error, :unsupported_frontend}
end
