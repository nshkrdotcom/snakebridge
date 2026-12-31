Code.require_file("paths.exs", __DIR__)
alias SnakeBridge.Observer.Linked
{opts, []} = OptionParser.parse!(System.argv(), strict: [windows_signing: [:string, :keep], tool_receipt: [:string, :keep], command_output: [:string, :keep]])
true = length(opts) == length(Enum.uniq_by(opts, &elem(&1, 0)))
SnakeBridge.Observer.Command.configure_receipt!(Path.expand(Keyword.fetch!(opts, :tool_receipt)),
  Path.expand(Keyword.fetch!(opts, :command_output)))
for {language, exe} <- [{"python", ContractPaths.python()}, {"rust", ContractPaths.guest()}] do
  entry = ContractPaths.entry(language)
  # Host signing policy is an explicit optional preparation input. Windows
  # requires it; signing without these approved credentials is never inferred.
  entry = if opts[:windows_signing], do: Map.put(entry, "windows_signing", opts[:windows_signing]), else: entry
  raw = JSON.decode!(File.read!("generated/#{language}.report.json"))
  report = %{plan_id: Map.fetch!(raw, "plan_id"), deployment_policy: Map.fetch!(raw, "deployment_policy")}
  {launcher, digest} = Linked.finalize_guest(entry, Path.expand(exe), __DIR__)
  Linked.seal(language, launcher, digest, "generated/lib/#{language}.ex", "generated/#{language}.json",
    Linked.approved(report, entry, __DIR__))
  FixtureInstallation.leased_binding(Path.expand("generated/releases"), language)
  IO.puts("#{language} executable SHA-256 #{digest}")
end
