defmodule SnakeBridgeExamples.MixProject do
  use Mix.Project

  def application, do: [extra_applications: if(Mix.env() in [:agent, :agent_fault], do: [:ssl], else: [])]

  def project do
    [
      app: :snakebridge_examples,
      version: "0.1.0",
      elixir: "~> 1.20.5",
      elixirc_paths:
        if(Mix.env() in [:prod, :independent, :agent, :agent_fault, :both, :client],
          do: ["generated/lib"],
          else: []
        ),
      deps: [
        {:snakebridge_observer, "2.0.0", path: "../tools/snakebridge_observer", only: :dev, runtime: false},
        {:snakebridge, "2.0.0", path: "../apps/snakebridge", only: [:dev, :prod, :independent, :agent, :agent_fault, :both]},
        {:snakebridge_runtime, "2.0.0", path: "../core/snakebridge_runtime"},
        {:snakepit_core, "2.0.0", path: "../../snakepit/core/snakepit_core"},
        {:sub_core, "0.2.0", path: "../../sub/core/sub_core", only: [:prod, :independent, :agent, :agent_fault, :both]},
        {:snakepit_sub, "2.0.0", path: "../../snakepit/extensions/snakepit_sub", only: [:prod, :both]},
        {:snakepit_sub_ind, "2.0.0",
         path: "../../snakepit/extensions/snakepit_sub_ind", only: [:independent, :agent, :agent_fault, :both]},
        {:sub_ind_core, "0.2.0",
         path: "../../sub/core/sub_ind_core", only: [:prod, :independent, :agent, :agent_fault, :both]},
        {:sub, "0.2.0", path: "../../sub/apps/sub", only: [:prod, :independent, :agent, :agent_fault, :both]}
      ]
    ]
  end
end
