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

  defp deps do
    case System.get_env("SNAKE_CONSUMER_MODE", "hex") do
      "hex" ->
        [{:snakepit, "~> 1.0.0"}, {:snakebridge, "~> 1.0.0"}]

      "path" ->
        [
          {:snakepit, path: System.fetch_env!("SNAKEPIT_ARTIFACT"), override: true},
          {:snakebridge, path: System.fetch_env!("SNAKEBRIDGE_ARTIFACT")}
        ]

      other ->
        Mix.raise("SNAKE_CONSUMER_MODE must be path or hex: #{inspect(other)}")
    end
  end
end
