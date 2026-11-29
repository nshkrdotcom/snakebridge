unless System.get_env("SNAKEBRIDGE_DEPENDENCY_MODE") == "published" do
  raise "Bridge projection requires SNAKEBRIDGE_DEPENDENCY_MODE=published; use scripts/weld.sh"
end

[
  schema: 2,
  workspace: [root: "..", projects: ["apps/*", "core/*"]],
  artifacts: [
    snakebridge: [
      layout: :flat,
      roots: ["apps/snakebridge"],
      flat: [readme: "README.md"],
      inputs: [
        [path: "mix.exs", type: :file],
        [path: "build_support/weld.exs", type: :file],
        [path: "scripts/weld.sh", type: :file]
      ],
      package: [
        name: "snakebridge",
        otp_app: :snakebridge,
        version: "1.0.0",
        elixir: "~> 1.18",
        description: "Python operations, object semantics and offline bindings over Snakepit",
        licenses: ["MIT"],
        links: %{"Source" => "https://github.com/nshkrdotcom/snakebridge"},
        dev_deps: [{:ex_doc, "~> 0.40.5", only: :dev, runtime: false}]
      ],
      docs: [main: "readme", mermaid: true],
      files: [docs: ["LICENSE", "guides"]],
      verify: [
        hex_build: true,
        hex_publish_check: false,
        context: ["SNAKEBRIDGE_DEPENDENCY_MODE"]
      ]
    ]
  ]
]
