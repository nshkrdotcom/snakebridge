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
        files: ~w(lib mix.exs)
      ],
      version: "1.0.0",
      elixir: "~> 1.18",
      deps: []
    ]
  end

  def application, do: [extra_applications: [:crypto]]
end
