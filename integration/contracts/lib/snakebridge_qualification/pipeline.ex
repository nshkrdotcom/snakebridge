defmodule SnakeBridge.Qualification.Pipeline do
  @moduledoc false
  alias SnakeBridge.Qualification.{Manifest, Command}

  def run(case_input, family, host_input, work, stage) do
    File.mkdir_p!(work)
    native = Path.join(work, "native-oracle")
    guest = Path.join(work, "guest-effects")
    File.mkdir!(native)
    File.mkdir!(guest)

    oracle =
      Map.merge(case_input["oracle"], Map.fetch!(case_input["oracle"]["hosts"], Manifest.host!()))

    Manifest.verify!(%{"path" => oracle["executable"], "sha256" => oracle["executable_sha256"]})
    native_output = Path.join(native, "observation.json")
    stage.("oracle")
    Manifest.verify!(%{"path" => oracle["source"], "sha256" => oracle["source_sha256"]})

    oracle_args =
      if family["language"] == "python",
        do: ["-I", "-B", oracle["source"]] ++ oracle["argv"],
        else: oracle["argv"]

    executed =
      Command.run(
        Path.expand(oracle["executable"]),
        oracle_args ++ ["--root", native, "--output", native_output],
        File.cwd!(),
        30_000
      )

    true = executed.status == "passed"
    expected = Manifest.json!(native_output)

    true =
      expected["schema"] == "snakebridge.ffi.observation/1" and expected["cleanup"] == "complete" and
        expected["live_objects"] == 0

    entry = prepare_entry(case_input["entry"], family, host_input, work)
    entry_path = Path.join(work, "library.json")
    Manifest.write!(entry_path, [entry])
    mix = Path.expand(host_input["mix"])
    stage.("observation")

    planned =
      Command.run(
        mix,
        ["snakebridge.bind", entry_path, "--plan"],
        File.cwd!(),
        180_000,
        16_777_216
      )

    if planned.status != "passed", do: throw({:pipeline_failure, "observation", planned.reason})
    review = last_json!(planned.output)
    plan = Map.fetch!(review, "id")
    true = Manifest.digest?(plan)
    [library] = review["libraries"]
    stage.("review")

    if library["blockers"] != [] do
      selected = Enum.find(library["entries"], &(&1["status"] == "blocked"))
      reason = if selected, do: selected["reason"], else: hd(library["blockers"])
      {:refused, "review", reason, expected}
    else
      output = Path.join(work, "generated")
      stage.("generation")

      generated =
        Command.run(
          mix,
          ["snakebridge.bind", entry_path, output, "--expect-plan", plan],
          File.cwd!(),
          180_000
        )

      true = generated.status == "passed"
      stage.("build")

      prepared =
        Command.run(
          mix,
          ["snakebridge.bind", entry_path, output, "--expect-plan", plan, "--prepare"],
          File.cwd!(),
          600_000,
          16_777_216
        )

      if prepared.status != "passed", do: throw({:pipeline_failure, "build", prepared.reason})
      identities = last_json!(prepared.output)
      stage.("seal")
      releases = identities["releases"]
      pin = identities["deployment_sha256"]
      manifest = Manifest.json!(Path.join([releases, pin, "manifest.json"]))
      true = manifest["schema"] == 3 and manifest["provenance"]["plan_id"] == plan
      inventory = Manifest.json!(Path.join(output, "inventory.json"))
      wrapper = Enum.find(inventory["files"], &String.starts_with?(&1["path"], "lib/"))
      true = is_map(wrapper)
      scenario = case_input["scenario"]

      call_input = %{
        "wrapper" => Path.join(output, wrapper["path"]),
        "wrapper_sha256" => wrapper["sha256"],
        "module" => entry["module"],
        "release_id" => identities["release_id"],
        "deployment_sha256" => pin,
        "releases" => releases,
        "language" => family["language"],
        "principal" => host_input["principal"],
        "workdir" => guest,
        "scenario" => scenario
      }

      call_path = Path.join(work, "call.json")
      observed_path = Path.join(work, "observation.json")
      Manifest.write!(call_path, call_input)
      stage.("launch")

      called =
        Command.run(
          mix,
          [
            "run",
            "--no-start",
            "--no-deps-check",
            Path.expand("fixtures/foundation/ffi_invoke.exs"),
            call_path,
            observed_path
          ],
          File.cwd!(),
          60_000
        )

      if called.status != "passed", do: throw({:pipeline_failure, "call", called.reason})
      stage.("call")
      observed = Manifest.json!(observed_path)
      stage.("cleanup")
      true = observed["schema"] == "snakebridge.ffi.observation/1"

      %{
        observed: observed,
        expected: expected,
        plan_id: plan,
        review_sha256: Manifest.hash(planned.output),
        artifacts: Manifest.tree!(work),
        native_command: Map.drop(executed, [:output]),
        guest_command: Map.drop(called, [:output])
      }
    end
  end

  defp prepare_entry(entry, family, host, work) do
    # Exactly one prepared environment and trusted route, never source imports.
    config = Path.join(work, "transport.json")
    handler = Map.fetch!(entry, "handler")

    transport = %{
      "kind" => "managed",
      "bootstrap" => true,
      "qualified_linked_custody" => true,
      "principal_policies" => %{handler["session_principal_policy_ref"] => host["principal"]}
    }

    Manifest.write!(config, transport)
    entry = Map.put(entry, "guest_transport", config)

    entry =
      if host["windows_signing"],
        do: Map.put(entry, "windows_signing", host["windows_signing"]),
        else: entry

    if family["language"] == "python" do
      entry |> Map.drop(~w(environment cargo_target)) |> Map.put("executable", host["python"])
    else
      cargo_project(entry, family, host, work)
    end
  end

  defp cargo_project(entry, family, host, work) do
    crates =
      SnakeBridge.Qualification.PackageInputs.verify!(
        host["package_artifacts"],
        host["package_results"]
      )

    roots = Map.new(crates, &{&1["name"], &1["root"]})
    package = family["package"]
    name = Map.fetch!(entry, "dependency_alias")
    true = Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, name)
    features = Map.get(entry, "features", [])
    true = is_list(features) and length(features) <= 64 and Enum.all?(features, &Manifest.id?/1)

    dependency =
      "#{name} = { package = #{toml(package["name"])}, version = #{toml("=" <> package["version"])}, default-features = #{Map.get(entry, "default_features", true)}, features = [#{Enum.map_join(features, ", ", &toml/1)}] }"

    sdk =
      Enum.map_join(
        [{"snakebridge-guest", "0.19.0"}, {"snakepit-guest", "0.15.0"}],
        "\n",
        fn {sdk, version} -> "#{sdk} = { version = \"=#{version}\", features = [\"tls\"] }" end
      )

    patch =
      Enum.map_join(roots, "\n", fn {name, path} -> "#{name} = { path = #{toml(path)} }" end)

    project = Path.join(work, "Cargo.toml")
    main = Map.fetch!(entry, "module") <> "/main.rs"
    true = Path.type(main) == :relative and not String.contains?(main, "..")

    File.write!(
      project,
      "[package]\nname = \"qualified-guest\"\nversion = \"0.1.0\"\nedition = \"2021\"\npublish = false\n[[bin]]\nname = \"qualified-guest\"\npath = #{toml("generated/native/" <> main)}\n[dependencies]\n#{dependency}\n#{sdk}\n[patch.crates-io]\n#{patch}\n",
      [:exclusive]
    )

    cargo = Path.expand(host["cargo"])

    locked =
      Command.run(
        cargo,
        ["generate-lockfile", "--offline", "--manifest-path", project],
        work,
        60_000
      )

    true = locked.status == "passed"

    metadata =
      Command.run(
        cargo,
        ["metadata", "--frozen", "--format-version", "1", "--manifest-path", project],
        work,
        60_000
      )

    true = metadata.status == "passed"
    meta = Manifest.decode!(metadata.output)

    for package <- meta["packages"] do
      case package["source"] do
        nil -> true = Path.dirname(package["manifest_path"]) in [work | Map.values(roots)]
        source -> true = String.starts_with?(source, "registry+")
      end
    end

    for a <- crates, do: verify_inventory!(roots[a["name"]], a["inventory"])

    entry
    |> Map.drop(~w(dependency_alias features default_features generated_main))
    |> Map.put("manifest", project)
    |> Map.drop(~w(environment cargo_target))
    |> Map.put("executable", host["rust_observer"])
  end

  defdelegate verify_inventory!(root, inventory), to: SnakeBridge.Qualification.PackageInputs
  defp toml(value), do: JSON.encode!(value)

  defp last_json!(text),
    do: text |> String.split("\n", trim: true) |> List.last() |> Manifest.decode!()
end
