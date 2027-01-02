defmodule SnakeBridge.RuntimeFixture.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_runtime_fixture,
      version: "0.19.0",
      elixir: "~> 1.20.5",
      test_elixirc_options: [docs: true],
      deps: [
        {:snakebridge_compiler, "0.19.0", path: "../../core/snakebridge_compiler", runtime: false},
        {:snakepit_sub, "0.15.0", path: "../../../snakepit/extensions/snakepit_sub"},
        {:sub_core, "0.1.0", path: "../../../sub/core/sub_core"},
        {:snakepit_pool, "0.15.0", path: "../../../snakepit/core/snakepit_pool"},
        {:snakepit_runtime, "0.15.0", path: "../../../snakepit/core/snakepit_runtime"},
        {:snakebridge, "0.19.0", path: "../../apps/snakebridge"},
        {:snakepit, "0.15.0", path: "../../../snakepit/core/snakepit"}
      ]
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]
end
