version = "../apps/snakebridge/VERSION" |> Path.expand(__DIR__) |> File.read!() |> String.trim()

[
  schema: 2,
  workspace: [root: "..", projects: ["apps/*"]],
  dependencies: [snakepit: [requirement: "== 1.0.0-dev.0", opts: []]],
  project_inputs: [
    "apps/snakebridge": [[path: "VERSION", type: :file, roles: [:metadata], target: :relative]]
  ],
  artifacts: [
    snakebridge: [
      layout: :flat,
      roots: ["apps/snakebridge"],
      flat: [readme: "apps/snakebridge/README.md"],
      package: [
        name: "snakebridge",
        otp_app: :snakebridge,
        version: version,
        elixir: "~> 1.18",
        description: "Semantic bindings and compiler skeleton over Snakepit",
        licenses: ["MIT"],
        links: %{"Source" => "https://github.com/nshkrdotcom/snakebridge"},
        dev_deps: [{:ex_doc, "~> 0.40.5", only: :dev, runtime: false}]
      ],
      files: [docs: ["LICENSE"]],
      docs: [main: "readme"],
      verify: [hex_build: true, hex_publish_check: false]
    ]
  ]
]
