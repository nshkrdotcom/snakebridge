defmodule SnakeBridge.Direct.MixProject do
  use Mix.Project
  def project do
    [app: :snakebridge_direct, version: "1.0.0", elixir: "~> 1.18",
     deps: [{:snakebridge_runtime, path: "../../core/snakebridge_runtime"},
            {:snakebridge_env, path: "../../tools/snakebridge_env"},
            {:snakepit_core, path: "../../../snakepit/core/snakepit_core"},
            {:pythonx, "~> 0.4", optional: true},
            {:snakepit_direct, path: "../../../snakepit/core/snakepit_direct"}]]
  end
end
