defmodule SnakeBridge.Compiler.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_compiler,
      description: "Pure compiler for reviewed SnakeBridge foreign operations.",
      package: [
        licenses: ["MIT"],
        links: %{
          "Source" =>
            "https://github.com/nshkrdotcom/snakebridge/tree/main/core/snakebridge_compiler"
        },
        files: ~w(lib mix.exs README.md LICENSE)
      ],
      version: "0.19.0",
      elixir: "~> 1.20.5",
      deps: []
    ]
  end

  def application, do: [extra_applications: [:crypto]]
end
