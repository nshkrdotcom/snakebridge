defmodule SnakeBridge.Runtime.MixProject do
  use Mix.Project

  def cli, do: [preferred_envs: ["hex.build": :package, "hex.publish": :package]]

  def project do
    [
      app: :snakebridge_runtime,
      description: "Runtime for generated SnakeBridge clients using Snakepit Core.",
      package: [
        licenses: ["MIT"],
        links: %{
          "Source" =>
            "https://github.com/nshkrdotcom/snakebridge/tree/main/core/snakebridge_runtime"
        },
        files: ~w(lib mix.exs README.md LICENSE)
      ],
      version: "0.19.0",
      elixir: "~> 1.20.5",
      deps: [dep(:snakepit_core, "0.15.0", "../../../snakepit/core/snakepit_core")]
    ]
  end

  def application, do: [extra_applications: [:crypto]]

  defp dep(app, requirement, path) do
    if Mix.env() == :package, do: {app, requirement}, else: {app, requirement, path: path}
  end
end
