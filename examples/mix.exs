defmodule MarkdownExamples.MixProject do
  use Mix.Project

  def application, do: [extra_applications: if(Mix.env() == :independent, do: [:ssl], else: [])]

  def project do
    [
      app: :markdown_examples,
      version: "0.1.0",
      elixir: "~> 1.20",
      elixirc_paths: if(Mix.env() in [:prod, :independent], do: ["generated"], else: []),
      deps: [
        {:snakebridge_observer,
         path: "../tools/snakebridge_observer", only: :dev, runtime: false},
        {:snakebridge_direct, path: "../apps/snakebridge_direct", only: [:prod, :independent]},
        {:snakepit_managed, path: "../../snakepit/core/snakepit_managed", only: :independent},
        {:sub_ind, path: "../../sub/apps/sub_ind", only: :independent}
      ]
    ]
  end
end
