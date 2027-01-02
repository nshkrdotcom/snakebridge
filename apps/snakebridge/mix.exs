defmodule SnakeBridge.MixProject do
  use Mix.Project

  def cli, do: [preferred_envs: ["hex.build": :package, "hex.publish": :package]]

  def project do
    [
      app: :snakebridge,
      description: "Host integration and launch verification for SnakeBridge clients.",
      package: [
        licenses: ["MIT"],
        links: %{
          "Source" => "https://github.com/nshkrdotcom/snakebridge/tree/main/apps/snakebridge"
        },
        files: ~w(lib mix.exs README.md LICENSE)
      ],
      version: "0.19.0",
      elixir: "~> 1.20.5",
      deps: [
        dep(:snakepit, "0.15.0", "../../../snakepit/core/snakepit"),
        dep(:snakepit_core, "0.15.0", "../../../snakepit/core/snakepit_core"),
        dep(:snakebridge_runtime, "0.19.0", "../../core/snakebridge_runtime"),
        {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
      ],
      docs: [
        main: "readme",
        extras: ["../../README.md" | Path.wildcard("../../guides/*.md")],
        assets: %{"../../assets" => "assets"}
      ]
    ]
  end

  def application, do: [extra_applications: [:crypto]]

  defp dep(app, requirement, path) do
    if Mix.env() == :package, do: {app, requirement}, else: {app, requirement, path: path}
  end
end
