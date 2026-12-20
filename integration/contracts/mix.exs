defmodule SnakeBridge.Contracts.MixProject do
  use Mix.Project
  def project do
    [app: :snakebridge_contracts, version: "0.1.0", elixir: "~> 1.20",
     elixirc_paths: ["generated/lib"],
     deps: [
       {:snakebridge, path: "../../apps/snakebridge"},
       {:snakebridge_direct, path: "../../core/snakebridge_direct"},
       {:snakepit_grpc, path: "../../../snakepit/extensions/snakepit_grpc"},
       {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
     ]]
  end
end
