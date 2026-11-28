defmodule Mix.Tasks.Snakebridge.Check do
  use Mix.Task

  @shortdoc "Check a bounded, checked-in binding manifest without starting a guest"
  @moduledoc """
  Set `snakebridge_manifest: MyApp.CheckedBindings` in the consumer's Mix
  project. The trusted module implements observations/0 (IR.Symbol structs)
  and selections/0 (explicit {local_alias, identity} pairs). Normal Mix
  compilation loads that module. This command performs read-only planning;
  it does not certify a published generation or execute any foreign code.
  """
  @impl Mix.Task
  def run([]) do
    Mix.Task.run("compile")
    module = Mix.Project.config()[:snakebridge_manifest]

    unless is_atom(module) and not is_nil(module) and Code.ensure_loaded?(module) and
             function_exported?(module, :observations, 0) and
             function_exported?(module, :selections, 0) do
      Mix.raise(
        "snakebridge_manifest must name a compiled module with observations/0 and selections/0"
      )
    end

    case SnakeBridge.Compiler.plan(module.observations(), module.selections()) do
      {:ok, plan} -> Mix.shell().info("Verified #{length(plan.exports)} selected binding exports")
      {:error, reason} -> Mix.raise("Invalid SnakeBridge manifest: #{inspect(reason)}")
    end
  end

  def run(_args), do: Mix.raise("Usage: mix snakebridge.check")
end
