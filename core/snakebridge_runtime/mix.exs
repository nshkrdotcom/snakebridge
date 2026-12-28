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
        files: ~w(lib mix.exs)
      ],
      version: "1.0.0",
      elixir: "~> 1.18",
      deps: [dep(:snakepit_core, "~> 1.0.0", "../../../snakepit/core/snakepit_core")]
    ]
  end

  def application, do: [extra_applications: [:crypto]]

  defp dep(app, requirement, path) do
    if Mix.env() == :package, do: {app, requirement}, else: {app, path: path}
  end
end
