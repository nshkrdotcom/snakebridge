Code.require_file("paths.exs", __DIR__)
Code.require_file("../tools/snakebridge_observer/lib/snake_bridge/command_lane.ex", __DIR__)
Code.require_file("../tools/snakebridge_observer/lib/snake_bridge/command_owner.ex", __DIR__)
Code.require_file("../tools/snakebridge_observer/lib/snake_bridge/command.ex", __DIR__)

defmodule Examples do
  @languages ~w(python rust)
  @samples ~w(basic concurrent media)
  @env [
    {"CARGO_TERM_QUIET", "true"},
    {"UV_PROJECT_ENVIRONMENT",
     Path.expand(ExamplePaths.library("python")["environment"], __DIR__)},
    {"RUSTUP_TOOLCHAIN", "1.98.0"},
    {"RUSTUP_AUTO_INSTALL", "0"}
  ]

  def main(["check"]), do: preflight(@languages, true)
  def main([]), do: run(@languages, @samples)
  def main(["local"]), do: run(@languages, @samples, nil, :local)

  def main(["local", "independent", config]),
    do: run(@languages, @samples, Path.expand(config), :local)

  def main(["both", config]), do: run(@languages, ["both"], Path.expand(config))
  def main(["independent", config]), do: run(@languages, @samples, Path.expand(config))

  def main([lang, sample]) when lang in @languages and sample in @samples,
    do: run([lang], [sample])

  def main(_),
    do:
      fail(
        "Usage: elixir examples/run.exs [check | local [independent CONFIG] | python|rust basic|concurrent|media | independent CONFIG | both CONFIG]"
      )

  defp preflight(languages, versions) do
    check_runtime()

    for path <- ~w(../../snakepit/core/snakepit/mix.exs ../../sub/native/Cargo.lock),
        not File.regular?(path),
        do: fail("Missing #{path}. Check out snakepit and sub beside snakebridge")

    tools = ~w(mix rustup cargo rustc) ++ if(ExamplePaths.windows?(), do: [], else: ["cc"])

    for tool <- tools ++ if("python" in languages, do: ["uv"], else: []) do
      System.find_executable(tool) || fail("Missing #{tool} on PATH. See examples/README.md")
    end

    command("mix", ~w(help hex.info))

    for tool <- ~w(cargo rustc),
        do: command("rustup", ["run", "1.98.0", tool, "--version"], stream: versions)

    if "python" in languages, do: command("uv", ["--version"], stream: versions)
    IO.puts("Preflight passed · #{Enum.map_join(languages, " + ", &String.capitalize/1)}")
  end

  defp check_runtime do
    unless (:os.type() == {:unix, :linux} or ExamplePaths.windows?()) and
             System.otp_release() == "29" and
             System.version() == "1.20.5",
           do: fail("Use Linux or Windows with Elixir 1.20.5 on OTP 29.1.2")
  end

  defp run(languages, samples, config \\ nil, channel \\ :stdio) do
    IO.puts("SnakeBridge · Generated Python and Rust clients")
    env = runtime_env(config, samples, channel)
    preflight(languages, false)
    IO.puts("Preparing locked dependencies and generated clients…")
    command("mix", ~w(deps.get --check-locked))

    if "python" in languages do
      command("uv", ~w(sync --locked --no-editable --python 3.13))

      command("uv", ~w(sync --locked --project ../tools/snakebridge_observer),
        uv_env: Path.expand("../tools/snakebridge_observer/.venv", __DIR__)
      )
    end

    if "rust" in languages do
      command(
        "cargo",
        ~w(build --locked --manifest-path ../native/Cargo.toml -p snakebridge-rust-observer)
      )
    end

    command("mix", ~w(run --no-start generate.exs) ++ languages)

    IO.puts("Preparing the runtime…")

    cases = for lang <- languages, sample <- samples, do: [lang, sample]

    if channel == :local and ExamplePaths.windows?() do
      command(
        "cargo",
        ~w(build --locked --release --manifest-path ../../snakepit/native/Cargo.toml -p snakepit-local)
      )
    end

    command("mix", ~w(run render.exs) ++ [Atom.to_string(channel)] ++ List.flatten(cases),
      stream: true,
      env: env,
      config: config
    )
  end

  defp runtime_env(nil, _, _), do: "prod"

  defp runtime_env(config, samples, _channel) do
    case JSON.decode!(File.read!(config)) do
      %{"route" => "local"} ->
        if samples == ["both"], do: "both", else: "independent"

      %{"route" => "agent"} when samples != ["both"] ->
        "agent"

      _ ->
        fail(
          "Choose an approved local or remote provider configuration. The both example requires the local provider."
        )
    end
  end

  defp command(tool, args, opts \\ []) do
    env =
      [
        {"SNAKEBRIDGE_EXAMPLE_CUSTODY", opts[:config]},
        {"MIX_ENV", Keyword.get(opts, :env, "dev")}
        | @env
      ] ++ if(opts[:uv_env], do: [{"UV_PROJECT_ENVIRONMENT", opts[:uv_env]}], else: [])

    result = if tool == "cargo" do
      SnakeBridge.Observer.Command.machine!(tool, args, env: env, cd: __DIR__, timeout: 600_000)
    else
      SnakeBridge.Observer.Command.capture!(tool, args, env: env, cd: __DIR__, timeout: 600_000)
    end
    if opts[:stream], do: IO.binwrite(result.output)
    :ok
  end

  defp fail(reason) do
    IO.puts(:stderr, reason)
    System.halt(1)
  end
end

File.cd!(__DIR__, fn -> Examples.main(System.argv()) end)
