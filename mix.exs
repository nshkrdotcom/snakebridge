defmodule SnakeBridge.Workspace.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_workspace,
      version: "0.19.0",
      elixir: "~> 1.20.5",
      elixirc_paths: [],
      build_path: Path.join([__DIR__, "_build", "tooling"]),
      deps_path: Path.join([__DIR__, "deps", "tooling"]),
      deps: [{:blitz, "== 0.5.0", only: [:dev, :test], runtime: false}],
      aliases: [
        setup: ["deps.get", "blitz.workspace deps_get"],
        test: ["blitz.workspace test"],
        ci: [
          "blitz.workspace deps_get",
          "format --check-formatted",
          "blitz.workspace format",
          "blitz.workspace test"
        ]
      ],
      blitz_workspace: [
        root: __DIR__,
        # Active qualification-only consumers: integration/contracts, examples.
        # No future Mix projects are selected.
        projects: [
          "apps/snakebridge",
          "core/snakebridge_compiler",
          "core/snakebridge_runtime",
          "tools/snakebridge_env",
          "tools/snakebridge_observer",
          "integration/consumer",
          "integration/runtime"
        ],
        tasks: [
          deps_get: [args: ["deps.get"], preflight?: false],
          format: [
            args: ["format", "--check-formatted", "mix.exs", "{config,lib,test}/**/*.{ex,exs}"]
          ],
          test: [
            args: ["test", "--warnings-as-errors"],
            mix_env: "test"
          ]
        ]
      ]
    ]
  end
end
