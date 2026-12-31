defmodule Mix.Tasks.Snakebridge.Foundation do
  use Mix.Task
  alias SnakeBridge.Foundation.{Report, Runner}
  alias SnakeBridge.Qualification.Manifest
  @shortdoc "Execute and verify the frozen finite foundation qualification coordinates"
  @moduledoc """
  Run from integration/contracts. Required inputs are explicit pinned actual host
  data; output is a fresh directory outside the three governed source roots.

      mix snakebridge.foundation run --case Q-05 --host-manifest PATH --output DIR
      mix snakebridge.foundation run --case EXP-D --host-manifest PATH --output DIR
      mix snakebridge.foundation run --case all --host-manifest PATH --output DIR
      mix snakebridge.foundation verify --results DIR --required qualification/foundation.schema.json

  Verify reads exactly one level of selected `*/results.json` run directories.
  Keep prior failed/exposed rounds outside that deliberately selected aggregate.
  A missing source producer is a source failure; a missing native host is open.
  """
  def run([action | args]) do
    opts = parse!(action, args)
    if action == "run" do
      SnakeBridge.Qualification.Operation.run!("snakebridge.foundation", fn -> execute(action, opts) end)
    else
      execute(action, opts)
    end
  end
  def run(_), do: Mix.raise("expected foundation run or verify")

  @doc false
  def parse!(action, args) do
    {opts, []} = OptionParser.parse!(args, strict: [case: [:string, :keep], host_manifest: [:string, :keep],
      output: [:string, :keep], results: [:string, :keep], required: [:string, :keep]])
    required = case action do
      "run" -> [:case, :host_manifest, :output]
      "verify" -> [:required, :results]
      _ -> raise ArgumentError, "unknown foundation action"
    end
    true = Enum.sort(Keyword.keys(opts)) == required
    opts
  end

  defp execute(action, opts) do
    Mix.Task.run("compile")
    Mix.Task.run("app.config")
    result = case action do
      "run" ->
        true = Enum.sort(Keyword.keys(opts)) == [:case, :host_manifest, :output]
        Runner.run(Keyword.fetch!(opts, :case), Keyword.fetch!(opts, :host_manifest), Keyword.fetch!(opts, :output))
      "verify" ->
        true = Enum.sort(Keyword.keys(opts)) == [:required, :results]
        Report.verify(Keyword.fetch!(opts, :results), Keyword.fetch!(opts, :required))
      _ -> Mix.raise("expected run or verify")
    end
    Mix.shell().info(Manifest.canonical(result))
    case result["state"] do
      "executed_passed" -> :ok
      "awaiting_host" -> System.halt(3)
      "invalid_evidence" -> System.halt(2)
      _ -> System.halt(1)
    end
  rescue
    error -> Mix.shell().error("Invalid foundation input or evidence: " <> String.slice(Exception.message(error), 0, 1024)); System.halt(2)
  end
end
