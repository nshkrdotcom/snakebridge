defmodule SnakeBridgeExamples.MixProject do
  use Mix.Project

  def application, do: [extra_applications: if(Mix.env() == :agent, do: [:ssl], else: [])]

  def project do
    [
      app: :snakebridge_examples,
      version: "0.1.0",
      elixir: "~> 1.20.5",
      elixirc_paths:
        if(Mix.env() in [:prod, :independent, :agent, :both, :client],
          do: ["generated/lib"],
          else: []
        ),
      deps: [
        {:snakebridge_observer, "0.19.0",
         path: "../tools/snakebridge_observer", only: :dev, runtime: false},
        {:snakebridge, "0.19.0",
         path: "../apps/snakebridge", only: [:dev, :prod, :independent, :agent, :both]},
        {:snakebridge_runtime, "0.19.0", path: "../core/snakebridge_runtime"},
        {:snakepit_core, "0.15.0", path: "../../snakepit/core/snakepit_core"},
        {:sub_core, "0.1.0",
         path: "../../sub/core/sub_core", only: [:prod, :independent, :agent, :both]},
        {:snakepit_sub, "0.15.0",
         path: "../../snakepit/extensions/snakepit_sub", only: [:prod, :both]},
        {:snakepit_sub_ind,
         path: "../../snakepit/extensions/snakepit_sub_ind", only: [:independent, :agent, :both]},
        {:sub_ind_core,
         path: "../../sub/core/sub_ind_core", only: [:prod, :independent, :agent, :both]},
        {:sub, "0.1.0", path: "../../sub/apps/sub", only: [:prod, :independent, :agent, :both]}
      ]
    ]
  end
end
