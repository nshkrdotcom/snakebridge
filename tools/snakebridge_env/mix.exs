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
        files: ~w(lib mix.exs)
      ],
      version: "1.0.0",
      elixir: "~> 1.18",
      deps: []
    ]

  def application, do: [extra_applications: [:crypto]]
end
