defmodule SnakeBridge.Contracts.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_contracts,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: ["generated/lib"],
      test_elixirc_options: [docs: true],
      deps: [
        {:stream_data, "1.4.0", only: :test},
        {:snakepit_sub, path: "../../../snakepit/extensions/snakepit_sub"},
        {:sub_core, path: "../../../sub_pinned/core/sub_core"},
        {:snakepit_pool, path: "../../../snakepit/core/snakepit_pool"},
        {:snakebridge, path: "../../apps/snakebridge"},
        {:snakebridge_observer,
         path: "../../tools/snakebridge_observer", only: [:dev, :test], runtime: false},
        {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
      ]
    ]
  end
end
