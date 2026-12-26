defmodule SnakeBridge.Workspace.MixProject do
  use Mix.Project

  def project do
    [
      app: :snakebridge_workspace,
      version: "1.0.0",
      elixir: "~> 1.18",
      elixirc_paths: [],
      build_path: Path.join([__DIR__, "_build", "tooling"]),
      deps_path: Path.join([__DIR__, "deps", "tooling"]),
      deps: [{:blitz, "== 0.5.0", only: [:dev, :test], runtime: false}],
      aliases: [
        setup: ["deps.get", "blitz.workspace deps_get"],
        test: ["blitz.workspace test"],
        ci: ["blitz.workspace deps_get", "blitz.workspace test"]
      ],
      blitz_workspace: [
        root: __DIR__,
        projects: [
          "apps/snakebridge",
          "core/snakebridge_compiler",
          "core/snakebridge_runtime",
          "tools/snakebridge_env",
          "tools/snakebridge_observer"
        ],
        tasks: [
          deps_get: [args: ["deps.get"], preflight?: false],
          test: [
            args: ["test", "--warnings-as-errors"],
            mix_env: "test"
          ]
        ]
      ]
    ]
  end
end
