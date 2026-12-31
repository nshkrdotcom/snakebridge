Mix.Task.run("app.config")
alias SnakeBridge.Foundation.{Host, PublicSlice, Registry}
alias SnakeBridge.Qualification.{Command, Manifest}
{options, []} = OptionParser.parse!(System.argv(), strict: [case: [:string, :keep], coordinate: [:string, :keep], host: [:string, :keep], output: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == [:case, :coordinate, :host, :output] and options[:case] == "Q-25"
Command.audit_root!(Path.join(Path.dirname(Path.expand(options[:output])), "commands"))
host = Host.read!(options[:host])
coordinate = Manifest.json!(options[:coordinate])
true = coordinate in Registry.select!("Q-25", host) and coordinate["owner"] == "release"
input = Host.input!(host, "release")
Manifest.exact!(input, ~w(deployments windows))
Manifest.exact!(input["deployments"], ~w(python rust))
artifact_inputs = Host.input!(host, "artifact_inputs")
true = artifact_inputs["native_selection"]["target"] == host["target"]
native = PublicSlice.native_selection!("both-providers", artifact_inputs)
root = Path.dirname(options[:output])
profiles = for language <- ~w(python rust), into: %{} do
  value = input["deployments"][language]
  Manifest.exact!(value, ~w(language digest exports manifest manifest_sha256 binding))
  true = value["language"] == language
  Manifest.exact!(value["binding"], ~w(kind path))
  true = value["binding"]["kind"] == "local"
  profile = %{language: language, digest: value["digest"], exports: value["exports"],
    manifest: value["manifest"], manifest_sha256: value["manifest_sha256"], binding: {:local, value["binding"]["path"]}}
  {:ok, resolved} = SnakeBridge.Launch.resolve(profile)
  # A copied manifest with changed bytes must refuse under the original pin,
  # before any custody acquisition. The actual installed release is untouched.
  tampered = Path.join(root, language <> "-changed-manifest.json")
  File.write!(tampered, Manifest.bytes!(profile.manifest) <> "\n", [:exclusive])
  {:error, _} = SnakeBridge.Launch.resolve(%{profile | manifest: tampered})
  {:ok, again} = SnakeBridge.Launch.resolve(profile)
  true = resolved == again
  {language, %{profile: profile, resolved: resolved}}
end
signature = if host["os"] == "windows" do
  tools = Host.input!(host, "authoring")
  true = tools["host_id"] == host["host_id"] and tools["target"] == host["target"]
  SnakeBridge.Observer.Command.configure_receipt!(host["inputs"]["authoring"]["path"],
    Path.join(root, "release-authoring-audit"))
  windows = input["windows"]
  Manifest.exact!(windows, ~w(policy fixture_script fixture_inputs))
  Enum.each(Map.values(windows), &Manifest.verify!/1)
  fixture_source = Path.join(host["repositories"]["sub"]["root"], "scripts/signature-fixtures.ps1")
  true = windows["fixture_script"]["sha256"] == Manifest.hash(Manifest.bytes!(fixture_source))
  policy = Manifest.json!(windows["policy"]["path"])
  profile = SnakeBridge.Observer.Signing.policy!(policy, "rust")
  for {relative, field} <- [{"build_support/native_scope.py", "native_scope_sha256"},
      {"build_support/native_scope_shell.py", "native_scope_shell_sha256"},
      {"scripts/native-scope.ps1", "native_scope_powershell_sha256"}] do
    true = Manifest.hash(Manifest.bytes!(Path.join(host["repositories"]["sub"]["root"], relative))) == profile[field]
  end
  native_python = SnakeBridge.Observer.Command.native_tools!()["python"]
  receipts = for language <- ~w(python rust), into: %{} do
    installed = profiles[language]
    {:ok, receipt} = SnakeBridge.Observer.Signing.verify(installed.resolved.executable, policy, language)
    resolved = installed.resolved
    {:ok, ^resolved} = SnakeBridge.Launch.resolve(installed.profile)
    {language, receipt}
  end
  fixture_inputs = Manifest.json!(windows["fixture_inputs"]["path"])
  true = fixture_inputs["release_script"]["sha256"] == policy["profiles"]["rust"]["release_script_sha256"]
  true = fixture_inputs["powershell"]["sha256"] == policy["profiles"]["rust"]["powershell_sha256"]
  true = fixture_inputs["signtool"]["sha256"] == profile["signtool_sha256"]
  output = Path.join(root, "native-signature-fixtures")
  command = SnakeBridge.Observer.Command.capture!(fixture_inputs["powershell"]["path"],
    ["-NoProfile", "-NonInteractive", "-File", windows["fixture_script"]["path"],
     "-Inputs", windows["fixture_inputs"]["path"], "-Output", output,
     "-NativePython", native_python["path"], "-NativePythonSha256", native_python["sha256"],
     "-NativeScopeSha256", profile["native_scope_sha256"], "-NativeScopeShellSha256", profile["native_scope_shell_sha256"],
     "-NativeScopePowerShellSha256", profile["native_scope_powershell_sha256"]],
    cd: root, timeout: 600_000, max_output: 8_388_608, expected_sha256: fixture_inputs["powershell"]["sha256"])
  Manifest.write!(Path.join(root, "signature-command.json"), Map.drop(command, [:output, :stderr]))
  File.write!(Path.join(root, "signature-command.log"), command.output, [:exclusive])
  true = command.state == "exited" and command.native_retirement_verified and command.owner_down_observed
  result = Manifest.json!(Path.join(output, "results.json"))
  true = result["schema"] == "sub.signature-fixture-results/1" and result["unresolved"] == []
  true = result["input_sha256"] == windows["fixture_inputs"]["sha256"]
  expected = ~w(single-authorized nested-authorized top-level-authorized nested-wrong-publisher failed-existing-signature-preserved nested-missing-timestamp post-sign-byte-drift wrong-pe-machine ancestor-junction)
  true = length(result["assertions"]) == 18
  for target <- ~w(x86_64-pc-windows-msvc aarch64-pc-windows-msvc) do
    selected = Enum.filter(result["assertions"], &(&1["target"] == target))
    true = Enum.sort(Enum.map(selected, & &1["case_id"])) == Enum.sort(expected)
    true = Enum.all?(selected, &(&1["state"] == "executed_passed" and &1["unchanged"] == true))
  end
  %{"receipts" => receipts, "negative_fixture" => result}
else
  true = is_nil(input["windows"])
  %{}
end
witnesses = if host["os"] == "windows", do: ~w(Q25.target Q25.final_bytes Q25.all_signatures Q25.negative_policy),
  else: ~w(Q25.target Q25.final_bytes Q25.drift_refusal)
true = Enum.sort(witnesses) == Enum.sort(coordinate["witnesses"])
Host.verify_sources!(host)
Manifest.write!(options[:output], %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => "Q-25",
  "target" => host["target"], "state" => "executed_passed", "witnesses" => witnesses,
  "observations" => %{"native" => native, "signatures" => signature,
    "deployments" => Map.new(profiles, fn {language, installed} -> {language, installed.resolved.deployment} end)},
  "cleanup" => "not_owned", "barriers" => ~w(native_artifact_verified sealed_bytes_verified changed_manifest_refused original_profile_reverified),
  "source_identity" => Map.new(host["repositories"], fn {name, repository} -> {name, repository["source_sha256"]} end), "seed" => host["seed"]})
