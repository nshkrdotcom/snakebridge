defmodule Mix.Tasks.Snakebridge.Generate do
  @moduledoc "Generates a client from reviewed binding inputs."
  use Mix.Task
  @shortdoc "Generate a new immutable binding tree from explicit offline data"

  def run([observations, selections, destination, namespace | reserved]) do
    Mix.Task.run("compile")

    case SnakeBridge.Build.generate(observations, selections, destination,
           namespace: namespace,
           reserved_modules: reserved
         ) do
      {:ok, manifest} ->
        Mix.shell().info("Generated #{length(manifest["files"])} source files in #{destination}")

      {:error, reason} ->
        Mix.raise("Binding generation failed: #{inspect(reason)}")
    end
  end

  def run(_),
    do:
      Mix.raise(
        "Usage: mix snakebridge.generate observations.etf selections.etf NEW_DIRECTORY NAMESPACE [RESERVED_MODULE ...]"
      )
end
