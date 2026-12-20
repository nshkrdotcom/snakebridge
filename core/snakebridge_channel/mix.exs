defmodule SnakeBridge.Channel.MixProject do
  use Mix.Project
  def project do
    [app: :snakebridge_channel, version: "1.0.0", elixir: "~> 1.18",
     deps: [{:snakebridge_runtime, path: "../snakebridge_runtime"},
            {:snakebridge_env, path: "../../tools/snakebridge_env"}]]
  end
end
