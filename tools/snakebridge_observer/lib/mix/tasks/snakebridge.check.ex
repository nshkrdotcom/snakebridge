defmodule Mix.Tasks.Snakebridge.Check do
  @moduledoc "Checks generated binding inputs."
  use Mix.Task
  @shortdoc "Verify the exact files of one committed binding generation"

  def run([destination]), do: verify(destination, [])

  def run([destination, observations, selections]),
    do: verify(destination, observations: observations, selections: selections)

  def run(_),
    do:
      Mix.raise(
        "Usage: mix snakebridge.check GENERATION_DIRECTORY [OBSERVATIONS_ETF SELECTIONS_ETF]"
      )

  defp verify(destination, opts) do
    Mix.Task.run("compile")

    case SnakeBridge.Build.verify(destination, opts) do
      {:ok, manifest} ->
        Mix.shell().info("Verified #{length(manifest["files"])} generated source files")

      {:error, reason} ->
        Mix.raise("Binding verification failed: #{inspect(reason)}")
    end
  end
end
