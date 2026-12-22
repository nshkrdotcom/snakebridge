defmodule Examples do
  @languages ~w(python rust)
  @samples ~w(basic concurrent)
  @target Path.join(__DIR__, "_build/native")
  @env [
    {"CARGO_TARGET_DIR", @target},
    {"UV_PROJECT_ENVIRONMENT", Path.join(__DIR__, ".venv")},
    {"RUSTUP_TOOLCHAIN", "1.98.0"},
    {"RUSTUP_AUTO_INSTALL", "0"}
  ]

  def main(["check"]), do: preflight(@languages)
  def main([]), do: run(@languages, @samples)

  def main([lang, sample]) when lang in @languages and sample in @samples,
    do: run([lang], [sample])

  def main(_), do: fail("Usage: elixir examples/run.exs [check | python|rust basic|concurrent]")

  defp preflight(languages) do
    unless :os.type() == {:unix, :linux} and System.otp_release() == "29" and
             Version.match?(System.version(), "~> 1.20.0"),
           do: fail("Use Linux with Elixir 1.20 on OTP 29")

    for path <- ~w(../../snakepit/core/snakepit_direct/mix.exs ../../sub/native/Cargo.lock),
        not File.regular?(path),
        do: fail("Missing #{path}. Check out snakepit and sub beside snakebridge")

    for tool <- ~w(mix rustup cargo rustc cc) ++ if("python" in languages, do: ["uv"], else: []) do
      System.find_executable(tool) || fail("Missing #{tool} on PATH. See examples/README.md")
    end

    command("mix", ~w(help hex.info), quiet: true)
    for tool <- ~w(cargo rustc), do: command("rustup", ["run", "1.98.0", tool, "--version"])
    if "python" in languages, do: command("uv", ["--version"])
    IO.puts("Preflight passed for #{Enum.join(languages, ", ")}")
  end

  defp run(languages, samples) do
    preflight(languages)
    command("mix", ~w(deps.get --check-locked))
    if "python" in languages, do: command("uv", ~w(sync --locked --python 3.13))

    if "rust" in languages do
      command(
        "cargo",
        ~w(build --locked --manifest-path ../native/Cargo.toml -p snakebridge-rust-observer)
      )
    end

    command("mix", ~w(run --no-start generate.exs) ++ languages)

    if "rust" in languages do
      command("cargo", ~w(build --locked --release --manifest-path rust/Cargo.toml))
    end

    cases = for lang <- languages, sample <- samples, do: [lang, sample]
    command("mix", ~w(run render.exs) ++ List.flatten(cases), env: "prod")
  end

  defp command(tool, args, opts \\ []) do
    env = [{"MIX_ENV", Keyword.get(opts, :env, "dev")} | @env]

    sink = if opts[:quiet], do: "", else: IO.stream(:stdio, :line)

    case System.cmd(tool, args, env: env, stderr_to_stdout: true, into: sink) do
      {_, 0} -> :ok
      {_, code} -> fail("#{tool} #{Enum.join(args, " ")} exited #{code}. See examples/README.md")
    end
  end

  defp fail(reason) do
    IO.puts(:stderr, reason)
    System.halt(1)
  end
end

File.cd!(__DIR__, fn -> Examples.main(System.argv()) end)
