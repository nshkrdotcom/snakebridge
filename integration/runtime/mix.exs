defmodule SnakeBridge.RuntimeFixture.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_runtime_fixture,
      version: "1.0.0",
      elixir: "~> 1.18",
      test_elixirc_options: [docs: true],
      deps: [
        {:snakebridge_compiler, path: "../../core/snakebridge_compiler", runtime: false},
        {:snakepit_sub, path: "../../../snakepit/extensions/snakepit_sub"},
        {:sub_core, path: "../../../sub_pinned/core/sub_core"},
        {:snakepit_pool, path: "../../../snakepit/core/snakepit_pool"},
        {:snakepit_runtime, path: "../../../snakepit/core/snakepit_runtime"},
        {:snakebridge, path: "../../apps/snakebridge"},
        {:snakepit, path: "../../../snakepit/core/snakepit"}
      ]
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]
end
