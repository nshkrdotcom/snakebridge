defmodule SnakeConsumer.MixProject do
  use Mix.Project

  def project do
    [
      app: :snake_consumer,
      version: "0.19.0",
      elixir: "~> 1.20.5",
      elixirc_paths: ["test/support"],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]

  defp deps, do: [{:snakebridge, "0.19.0", path: "../../apps/snakebridge"}]
end
