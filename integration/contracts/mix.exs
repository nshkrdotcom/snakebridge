defmodule SnakeBridge.Contracts.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_contracts,
      version: "0.1.0",
      elixir: "~> 1.20.5",
      elixirc_paths: ["lib", "generated/lib"],
      test_elixirc_options: [docs: true],
      deps: [
        {:stream_data, "1.4.0", only: :test},
        {:snakepit_sub, "2.0.0", path: "../../../snakepit/extensions/snakepit_sub"},
        {:snakepit_sub_ind, "2.0.0", path: "../../../snakepit/extensions/snakepit_sub_ind"},
        {:sub_core, "0.2.0", path: "../../../sub/core/sub_core"},
        {:snakepit_pool, "2.0.0", path: "../../../snakepit/core/snakepit_pool"},
        {:snakepit_runtime, "2.0.0", path: "../../../snakepit/core/snakepit_runtime"},
        {:snakebridge, "2.0.0", path: "../../apps/snakebridge"},
        {:snakebridge_observer, "2.0.0", path: "../../tools/snakebridge_observer", only: [:dev, :test], runtime: false},
        {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
      ]
    ]
  end
end
