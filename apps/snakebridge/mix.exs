defmodule SnakeBridge.MixProject do
  use Mix.Project

  def project do
    [app: :snakebridge, version: "1.0.0", elixir: "~> 1.18",
     deps: [
       {:snakepit, path: "../../../snakepit/core/snakepit"},
       {:snakebridge_direct, path: "../snakebridge_direct"},
       {:snakepit_core, path: "../../../snakepit/core/snakepit_core"},
       {:snakebridge_runtime, path: "../../core/snakebridge_runtime"},
       {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
     ],
     docs: [
       main: "readme",
       extras: ["../../README.md" | Path.wildcard("../../guides/*.md")],
       assets: %{"../../assets" => "assets"}
     ]]
  end

  def application, do: [extra_applications: [:crypto]]
end
