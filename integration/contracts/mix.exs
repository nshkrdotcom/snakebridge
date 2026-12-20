defmodule SnakeBridge.Contracts.MixProject do
  use Mix.Project
  def project do
    [app: :snakebridge_contracts, version: "0.1.0", elixir: "~> 1.20",
     elixirc_paths: ["generated/lib"],
     deps: [
       {:stream_data, "1.4.0", only: :test},
       {:snakebridge_lite, path: "../../apps/snakebridge_lite"},
       {:snakebridge_channel, path: "../../core/snakebridge_channel"},
       {:snakebridge_observer, path: "../../tools/snakebridge_observer", only: [:dev, :test], runtime: false},
       {:snakepit_worker, path: "../../../snakepit/core/snakepit_worker"},
       {:snakepit_sub, path: "../../../snakepit/extensions/snakepit_sub"},
       {:snakepit_grpc, path: "../../../snakepit/extensions/snakepit_grpc"},
       {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
     ]]
  end
end
