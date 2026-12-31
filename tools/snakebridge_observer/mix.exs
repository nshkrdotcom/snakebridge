defmodule SnakeBridge.Observer.MixProject do
  use Mix.Project

  def cli, do: [preferred_envs: ["hex.build": :package, "hex.publish": :package]]

  def project do
    [
      app: :snakebridge_observer,
      description: "Build-time Python and Rust discovery and generation for SnakeBridge.",
      package: [
        licenses: ["MIT"],
        links: %{
          "Source" =>
            "https://github.com/nshkrdotcom/snakebridge/tree/main/tools/snakebridge_observer"
        },
        files: ~w(lib mix.exs priv/python/**/*.py priv/commands/*.py priv/commands/*.ps1 README.md LICENSE)
      ],
      version: "2.0.0",
      elixir: "~> 1.20.5",
      deps: [
        dep(:snakebridge_env, "2.0.0", "../snakebridge_env"),
        dep(:snakebridge_compiler, "2.0.0", "../../core/snakebridge_compiler")
      ]
    ]
  end

  def application, do: [extra_applications: [:crypto]]

  defp dep(app, requirement, path) do
    if Mix.env() == :package, do: {app, requirement}, else: {app, requirement, path: path}
  end
end
