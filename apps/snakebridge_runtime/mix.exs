defmodule SnakeBridge.Runtime.MixProject do
  use Mix.Project

  def project do
    [app: :snakebridge_runtime, version: "1.0.0", elixir: "~> 1.18", deps: [pit_dep()]]
  end

  def application, do: [extra_applications: [:crypto]]

  defp pit_dep do
    case System.get_env("SNAKEBRIDGE_DEPENDENCY_MODE", "source") do
      "source" -> {:snakepit_core, path: "../../../snakepit/apps/snakepit_core"}
      "published" -> {:snakepit, "~> 1.0.0"}
      other -> Mix.raise("SNAKEBRIDGE_DEPENDENCY_MODE must be source or published, got: #{inspect(other)}")
    end
  end
end
