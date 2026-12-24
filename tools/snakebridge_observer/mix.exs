defmodule SnakeBridge.Observer.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_observer,
      version: "1.0.0",
      elixir: "~> 1.18",
      deps: [
        {:snakebridge_env, path: "../snakebridge_env"},
        {:snakebridge_compiler, path: "../../core/snakebridge_compiler"}
      ]
    ]
  end

  def application, do: [extra_applications: [:crypto]]
end
