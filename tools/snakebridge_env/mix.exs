defmodule SnakeBridge.Env.MixProject do
  use Mix.Project

  def project,
    do: [
      app: :snakebridge_env,
      description: "Build-time environment resolution for SnakeBridge.",
      package: [
        licenses: ["MIT"],
        links: %{
          "Source" => "https://github.com/nshkrdotcom/snakebridge/tree/main/tools/snakebridge_env"
        },
        files: ~w(lib mix.exs README.md LICENSE)
      ],
      version: "0.19.0",
      elixir: "~> 1.20.5",
      deps: []
    ]

  def application, do: [extra_applications: [:crypto]]
end
