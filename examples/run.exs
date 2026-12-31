Code.require_file("paths.exs", __DIR__)
unless Code.ensure_loaded?(SnakeBridge.Observer.Command),
  do: raise("run from the prepared examples project with the selected Mix: mix run --no-compile --no-start run.exs")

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

  def main(args) do
    {options, selected} = OptionParser.parse!(args, strict: [tool_receipt: [:string, :keep], command_output: [:string, :keep]])
    true = length(options) == length(Enum.uniq_by(options, &elem(&1, 0)))
    path = Path.expand(Keyword.fetch!(options, :tool_receipt))
    audit = Path.expand(Keyword.fetch!(options, :command_output))
    true = File.regular?(path) and not File.exists?(audit)
    Process.put({__MODULE__, :tool_receipt}, path)
    Process.put({__MODULE__, :command_output}, audit)
    SnakeBridge.Observer.Command.configure_receipt!(path, audit)
    SnakeBridge.Observer.Operation.run!("public-examples", fn -> selected_main(selected) end)
  end

  defp selected_main(["check"]), do: preflight(@languages, true)
  defp selected_main([]), do: run(@languages, @samples)
  defp selected_main(["local"]), do: run(@languages, @samples, nil, :local)

  defp selected_main(["local", "independent", config]),
    do: run(@languages, @samples, Path.expand(config), :local)

  defp selected_main(["both", config]), do: run(@languages, ["both"], Path.expand(config))
  defp selected_main(["independent", config]), do: run(@languages, @samples, Path.expand(config))

  defp selected_main([lang, sample]) when lang in @languages and sample in @samples,
    do: run([lang], [sample])

  defp selected_main(_),
    do:
      fail(
        "Usage: mix run --no-compile --no-start run.exs --tool-receipt ABS_ACTUAL_TOOLS_RECEIPT --command-output ABS_FRESH_EVIDENCE [check | local [independent CONFIG] | python|rust basic|concurrent|media | independent CONFIG | both CONFIG]"
      )

  defp preflight(languages, versions) do
    check_runtime()

    for path <- ~w(../../snakepit/core/snakepit/mix.exs ../../sub/native/Cargo.lock),
        not File.regular?(path),
        do: fail("Missing #{path}. Check out snakepit and sub beside snakebridge")

    for tool <- ~w(mix cargo rustc)a, do: SnakeBridge.Observer.Command.selected!(tool)

    command("mix", ~w(help hex.info))

    for tool <- ~w(cargo rustc), do: command(tool, ["--version"], stream: versions)
    if "python" in languages,
      do: command(SnakeBridge.Observer.Command.selected!(:python), ["--version"], stream: versions)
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
    IO.puts("Generating clients from the prepared, pinned tools and environments…")
    command("mix", ~w(run --no-start generate.exs) ++ ["--tool-receipt", Process.get({__MODULE__, :tool_receipt}),
      "--command-output", Path.join(Process.get({__MODULE__, :command_output}), "generation")] ++ languages)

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
