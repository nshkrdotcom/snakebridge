defmodule SnakeBridge.MixProject do
  use Mix.Project
  @version __DIR__ |> Path.join("VERSION") |> File.read!() |> String.trim()

  def project do
    [
      app: :snakebridge,
      version: @version,
      elixir: "~> 1.18",
      description: "Semantic bindings and compiler skeleton over Snakepit",
      elixirc_paths: elixirc_paths(Mix.env()),
      # Source checkouts are siblings. Weld replaces only this external source
      # declaration with the canonical existing-package dependency in weld.exs.
      deps: [
        {:snakepit, path: "../../../snakepit/apps/snakepit"},
        {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
      ],
      package: [
        licenses: ["MIT"],
        links: %{"Source" => "https://github.com/nshkrdotcom/snakebridge"},
        files: ~w(lib priv mix.exs README.md VERSION LICENSE)
      ]
    ]
  end

  # Bindings and a compiler do not earn an independent supervision tree.
  def application, do: [extra_applications: [:logger, :crypto]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
