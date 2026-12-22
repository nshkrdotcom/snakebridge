# Run with elixir scripts/doctor.exs [tools|ready|live]. Never fetch or build.
defmodule ContractDoctor do
  @root Path.expand("..", __DIR__)
  @consumer Path.join(@root, "integration/contracts")
  def run(args) do
    profile =
      case args do
        [] -> "ready"
        [name] when name in ["tools", "ready", "live"] -> name
        _ -> fail("expected tools, ready or live")
      end

    case :os.type() do
      {:unix, :linux} -> :ok
      {:win32, _} -> :ok
      {:unix, :darwin} -> fail("unsupported_platform: macOS qualification deferred")
      _ -> fail("unsupported platform")
    end

    unless System.version() == "1.20.5" and to_string(:erlang.system_info(:otp_release)) == "29" and
             to_string(System.build_info()[:otp_release]) == "29",
           do: fail("use Elixir 1.20.5 built for OTP 29")

    otp = Path.join([to_string(:code.root_dir()), "releases", "29", "OTP_VERSION"])

    unless File.regular?(otp) and String.trim(File.read!(otp)) == "29.1.2",
      do: fail("expected OTP 29.1.2")

    for tool <- ~w(erl elixir mix), do: executable(tool)
    command("mix", ["help", "hex.info"], @consumer, [{"HEX_OFFLINE", "1"}])
    extras(profile)

    unless profile == "tools" do
      lock = file(Path.join(@consumer, "mix.lock")) |> File.read!()

      for name <- ~w(boundary telemetry ex_doc stream_data) do
        unless String.contains?(lock, ~s("#{name}":)), do: fail("unlocked package #{name}")
        file(Path.join([@consumer, "deps", name, "mix.exs"]))
      end

      command("mix", ["deps.loadpaths", "--no-compile", "--no-listeners"], @consumer, [
        {"MIX_ENV", "test"},
        {"HEX_OFFLINE", "1"}
      ])
    end

    IO.puts("Prerequisites available for #{profile}. No tests run. No production qualification.")
  end

  defp fail(reason) do
    IO.puts(:stderr, "BLOCKED: #{reason}. See guides/contract_development.md")
    System.halt(2)
  end

  defp file(path) do
    unless File.regular?(path) and File.stat!(path).size > 0, do: fail("missing #{path}")
    path
  end

  defp executable(name), do: System.find_executable(name) || fail("missing #{name}")

  defp command(tool, args, cwd, env \\ []) do
    path = if Path.type(tool) == :absolute, do: file(tool), else: executable(tool)

    case System.cmd(path, args, cd: cwd, env: env, stderr_to_stdout: true) do
      {output, 0} -> output
      {_, code} -> fail("#{Path.basename(tool)} #{hd(args)} exited #{code}")
    end
  end

  defp extras(profile) do
    windows = match?({:win32, _}, :os.type())
    rust = Path.join(@root, "native")
    target = if windows, do: "x86_64-pc-windows-msvc", else: "x86_64-unknown-linux-gnu"
    toolchain = "1.98.0-" <> target

    for path <- [
          "../snakepit/core/snakepit/mix.exs",
          "../snakepit/extensions/snakepit_sub/mix.exs",
          "../snakepit/extensions/snakepit_grpc/mix.exs",
          "../sub/apps/sub/mix.exs",
          "../sub/native/Cargo.lock"
        ],
        do: file(Path.expand(path, @root))

    executable("rustc")
    executable("cargo")
    executable(if windows, do: "link.exe", else: "cc")
    installed = command("rustup", ["toolchain", "list"], @root)

    unless Enum.any?(
             String.split(installed, "\n"),
             &String.starts_with?(&1 <> " ", toolchain <> " ")
           ),
           do: fail("install #{toolchain} with rustup first")

    for tool <- ["cargo", "rustc"] do
      version = command("rustup", ["run", toolchain, tool, "--version"], rust)
      unless String.starts_with?(version, tool <> " 1.98.0 "), do: fail("wrong #{tool} version")
    end

    executable("uv")

    python =
      Path.join(@root, if(windows, do: ".venv/Scripts/python.exe", else: ".venv/bin/python"))

    command(
      python,
      [
        "-I",
        "-c",
        """
        import sys
        if sys.prefix == sys.base_prefix or sys.version_info[:2] != (3, 13):
            raise SystemExit("use a CPython 3.13 venv")
        """
      ],
      @root
    )

    if profile != "tools" do
      command("uv", ["pip", "check", "--python", python], @root)

      command(
        python,
        [
          "-I",
          "-c",
          """
          from importlib.metadata import version
          import snakepit_guest.driver, snakebridge_guest.linked, linked_fixture
          for package in ("snakepit-guest","snakebridge-guest","linked-fixture"):
              if version(package)!="1.0.0": raise SystemExit("incorrect guest version")
          """
        ],
        @root
      )

      for workspace <- [
            rust,
            Path.join(@consumer, "guest"),
            Path.expand("../snakepit/native", @root),
            Path.expand("../sub/native", @root)
          ] do
        file(Path.join(workspace, "Cargo.lock"))

        command(
          "rustup",
          [
            "run",
            toolchain,
            "cargo",
            "metadata",
            "--format-version",
            "1",
            "--filter-platform",
            target,
            "--frozen"
          ],
          workspace
        )
      end
    end

    if profile == "live" do
      for file <-
            ~w(generated/lib/rust.ex generated/lib/python.ex generated/rust.json generated/python.json generated/releases/python.pin generated/releases/rust.pin) do
        file(Path.join(@consumer, file))
      end

      target_dir =
        if windows,
          do: System.fetch_env!("CARGO_TARGET_DIR"),
          else: Path.join(@consumer, "guest/target")

      file(
        Path.join(
          target_dir,
          if(windows, do: "release/reviewed-guest.exe", else: "release/reviewed-guest")
        )
      )
    end
  end
end

ContractDoctor.run(System.argv())
