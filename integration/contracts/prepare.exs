Code.require_file("paths.exs", __DIR__)
alias SnakeBridge.Observer.Linked
{options, []} = OptionParser.parse!(System.argv(), strict: [windows_signing: :string])

for {language, exe} <- [{"python", ContractPaths.python()}, {"rust", ContractPaths.guest()}] do
  entry =
    ContractPaths.entry(language, SnakeBridge.Compiler.Deployment.limits())
    |> FixtureInstallation.signing(options[:windows_signing])

  raw = JSON.decode!(File.read!("generated/#{language}.report.json"))

  report = %{
    plan_id: Map.fetch!(raw, "plan_id"),
    deployment_policy: Map.fetch!(raw, "deployment_policy")
  }

  {launcher, digest} = Linked.finalize_guest(entry, Path.expand(exe), __DIR__)

  Linked.seal(
    language,
    launcher,
    digest,
    "generated/lib/#{language}.ex",
    "generated/#{language}.json",
    Linked.approved(report, entry, __DIR__)
  )

  FixtureInstallation.leased_binding(Path.expand("generated/releases"), language)
  IO.puts("#{language} executable SHA-256 #{digest}")
end
