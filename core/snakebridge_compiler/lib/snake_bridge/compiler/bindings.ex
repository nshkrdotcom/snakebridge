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
      {:ok, %{interface: Compiler.generation_id(plan), elixir: artifacts, guest: []}}
    end
  end

  def generate(:rust, observation, selections, opts),
    do: Compiler.Rust.generate(observation, selections, opts)

  def generate(_, _, _, _), do: {:error, :unsupported_frontend}
end
