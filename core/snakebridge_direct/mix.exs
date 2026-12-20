defmodule SnakeBridge.Direct.MixProject do
  use Mix.Project

  def project do
    [app: :snakebridge_direct, version: "0.1.0", elixir: ">= 1.20.0",
     deps: [
       {:snakebridge_runtime, path: "../snakebridge_runtime"},
       {:snakepit_worker, path: "../../../snakepit/core/snakepit_worker"},
       {:snakepit_sub, path: "../../../snakepit/extensions/snakepit_sub"},
       {:snakepit_grpc, path: "../../../snakepit/extensions/snakepit_grpc", optional: true}
     ]]
  end
end
