defmodule SnakeBridge.Env.MixProject do
  use Mix.Project
  def project, do: [app: :snakebridge_env, version: "1.0.0", elixir: "~> 1.18", deps: []]
  def application, do: [extra_applications: [:crypto]]
end
