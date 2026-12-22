defmodule MarkdownExamples.MixProject do
  use Mix.Project

  def project do
    [
      app: :markdown_examples,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: if(Mix.env() == :prod, do: ["generated"], else: []),
      deps: [
        {:snakebridge_observer,
         path: "../tools/snakebridge_observer", only: :dev, runtime: false},
        {:snakebridge_direct, path: "../apps/snakebridge_direct", only: :prod}
      ]
    ]
  end
end
