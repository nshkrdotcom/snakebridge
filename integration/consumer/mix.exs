defmodule SnakeConsumer.MixProject do
  use Mix.Project

  def project do
    [
      app: :snake_consumer,
      version: "1.0.0",
      elixir: "~> 1.18",
      elixirc_paths: ["test/support"],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]

  defp deps, do: [{:snakepit_lite, "~> 1.0.0"}, {:snakebridge_lite, "~> 1.0.0"}, {:snakepit, "~> 1.0.0"}, {:snakebridge, "~> 1.0.0"}]
end
