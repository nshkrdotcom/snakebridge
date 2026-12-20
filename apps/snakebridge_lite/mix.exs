defmodule SnakeBridge.Lite.MixProject do
  use Mix.Project
  def project do
    [app: :snakebridge_lite, version: "1.0.0", elixir: "~> 1.18",
     deps: [{:snakebridge_runtime, path: "../../core/snakebridge_runtime"},
            {:snakepit_lite, path: "../../../snakepit/core/snakepit_lite"}]]
  end
end
