defmodule SnakeBridge.Workspace.MixProject do
  use Mix.Project
  @compile {:no_warn_undefined, Blitz}

  def project do
    mode = dependency_mode!()
    source_env = fn _ -> %{"SNAKEBRIDGE_DEPENDENCY_MODE" => "source"} end

    [
      app: :snakebridge_workspace,
      version: "1.0.0",
      elixir: "~> 1.18",
      elixirc_paths: [],
      build_path: Path.join([__DIR__, "_build", "tooling", mode]),
      deps_path: Path.join([__DIR__, "deps", "tooling", mode]),
      deps: [
        {:blitz, "== 0.5.0", only: [:dev, :test], runtime: false},
        {:weld, "== 0.20.3", only: [:dev, :test], runtime: false},
        {:ex_doc, "~> 0.40.5", only: :dev, runtime: false}
      ],
      aliases: [
        setup: ["deps.get", "blitz.workspace deps_get"],
        test: ["blitz.workspace test"],
        ci: [
          "blitz.workspace deps_get",
          "blitz.workspace compile",
          "blitz.workspace test"
        ],
        docs: &docs/1
      ],
      blitz_workspace: [
        root: __DIR__,
        projects: ["apps/*", "core/*"],
        tasks: [
          deps_get: [args: ["deps.get"], preflight?: false, env: source_env],
          compile: [args: ["compile", "--warnings-as-errors"], env: source_env],
          test: [
            args: ["test", "--warnings-as-errors"],
            mix_env: "test",
            env: source_env
          ]
        ]
      ]
    ]
  end

  defp dependency_mode! do
    case System.get_env("SNAKEBRIDGE_DEPENDENCY_MODE", "source") do
      mode when mode in ["source", "published"] ->
        mode

      other ->
        Mix.raise("SNAKEBRIDGE_DEPENDENCY_MODE must be source or published: #{inspect(other)}")
    end
  end

  defp docs(args) do
    stages =
      for argv <- [["deps.get"], ["docs", "--warnings-as-errors" | args]] do
        %{
          commands: [
            Blitz.command(
              id: "snakebridge-docs",
              command: "mix",
              args: argv,
              cd: Path.join(__DIR__, "apps/snakebridge"),
              env: %{"MIX_ENV" => "dev", "SNAKEBRIDGE_DEPENDENCY_MODE" => "source"}
            )
          ]
        }
      end

    Blitz.run!(stages)
  end
end
