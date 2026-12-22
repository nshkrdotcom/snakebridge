defmodule SnakeBridge.Runtime.MixProject do
  use Mix.Project

  def project do
    [app: :snakebridge_runtime, version: "1.0.0", elixir: "~> 1.18", deps: [pit_dep()]]
  end

  def application, do: [extra_applications: [:crypto]]

  defp pit_dep, do: {:snakepit_core, path: "../../../snakepit/core/snakepit_core"}
end
