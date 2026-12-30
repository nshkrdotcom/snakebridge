defmodule SnakeBridgeExamples.MixProject do
  use Mix.Project

  def application, do: [extra_applications: if(Mix.env() == :agent, do: [:ssl], else: [])]

  def project do
    [
      app: :snakebridge_examples,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths:
        if(Mix.env() in [:prod, :independent, :agent, :both, :client],
          do: ["generated/lib"],
          else: []
        ),
      deps: [
        {:snakebridge_observer,
         path: "../tools/snakebridge_observer", only: :dev, runtime: false},
        {:snakebridge,
         path: "../apps/snakebridge", only: [:dev, :prod, :independent, :agent, :both]},
        {:snakebridge_runtime, path: "../core/snakebridge_runtime"},
        {:snakepit_core, path: "../../snakepit/core/snakepit_core"},
        {:sub_core,
         path: "../../sub_pinned/core/sub_core", only: [:prod, :independent, :agent, :both]},
        {:snakepit_sub, path: "../../snakepit/extensions/snakepit_sub", only: [:prod, :both]},
        {:snakepit_sub_ind,
         path: "../../snakepit/extensions/snakepit_sub_ind", only: [:independent, :agent, :both]},
        {:sub_ind_core,
         path: "../../sub_pinned/core/sub_ind_core", only: [:independent, :agent, :both]},
        {:sub_ind, path: "../../sub_pinned/apps/sub_ind", only: [:independent, :both]},
        {:sub_ind_remote, path: "../../sub_pinned/apps/sub_ind_remote", only: [:agent]}
      ]
    ]
  end
end
