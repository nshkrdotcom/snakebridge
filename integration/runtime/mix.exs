defmodule SnakeBridge.RuntimeFixture.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_runtime_fixture,
      version: "1.0.0",
      elixir: "~> 1.18",
      elixirc_paths: ["test/support"],
      deps: [
        {:snakebridge, path: "../../apps/snakebridge"},
        {:snakepit, path: "../../../snakepit/apps/snakepit"}
      ]
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]
end
