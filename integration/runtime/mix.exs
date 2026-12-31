defmodule SnakeBridge.RuntimeFixture.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_runtime_fixture,
      version: "2.0.0",
      elixir: "~> 1.20.5",
      test_elixirc_options: [docs: true],
      deps: [
        {:snakebridge_compiler, "2.0.0", path: "../../core/snakebridge_compiler", runtime: false},
        {:snakepit_sub, "2.0.0", path: "../../../snakepit/extensions/snakepit_sub"},
        {:sub_core, "0.2.0", path: "../../../sub/core/sub_core"},
        {:snakepit_pool, "2.0.0", path: "../../../snakepit/core/snakepit_pool"},
        {:snakepit_runtime, "2.0.0", path: "../../../snakepit/core/snakepit_runtime"},
        {:snakebridge, "2.0.0", path: "../../apps/snakebridge"},
        {:snakepit, "2.0.0", path: "../../../snakepit/core/snakepit"}
      ]
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]
end
