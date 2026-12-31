Code.require_file("paths.exs", __DIR__)
alias SnakeBridge.Compiler.{Deployment, Identity, Surface}
alias SnakeBridge.Observer.Linked
{options, []} = OptionParser.parse!(System.argv(), strict: [windows_signing: [:string, :keep], tool_receipt: [:string, :keep], command_output: [:string, :keep]])
true = length(options) == length(Enum.uniq_by(options, &elem(&1, 0)))
SnakeBridge.Observer.Command.configure_receipt!(Path.expand(Keyword.fetch!(options, :tool_receipt)),
  Path.expand(Keyword.fetch!(options, :command_output)))
python = Path.expand(ContractPaths.python())
site = SnakeBridge.Observer.Command.capture!(python, ["-I", "-B", "-c", "import sysconfig; print(sysconfig.get_path('purelib'))"], timeout: 30_000, max_output: 4096).output
site = String.trim(site)
true = Path.type(site) == :absolute
source = Path.expand("fixtures/foundation/application/snakebridge_application.py")
application = Path.join(site, "snakebridge_application.py")
case File.read(application) do
  {:ok, bytes} -> true = bytes == File.read!(source)
  {:error, :enoent} -> File.write!(application, File.read!(source), [:exclusive])
end
sha = fn path -> :crypto.hash(:sha256, File.read!(path)) |> Base.encode16(case: :lower) end
for {installed, reviewed} <- [{"reflection_fixture.py", "fixtures/python/reflection_fixture.py"},
    {"snakebridge_guest/guest.py", "../../python/src/snakebridge_guest/guest.py"},
    {"snakebridge_guest/launch.py", "../../python/src/snakebridge_guest/launch.py"}] do
  true = sha.(Path.join(site,installed)) == sha.(Path.expand(reviewed))
end
identities = for profile <- ~w(trusted_dynamic constrained_service), into: %{} do
  resources = profile == "trusted_dynamic"
  limits = Deployment.limits() |> Map.merge(if(resources, do: %{"live_handles" => 1024, "scopes" => 4096},
    else: %{"live_handles" => 0, "scopes" => 0, "payload_handles" => 0}))
  handler = %{"allowed_access_profiles" => [profile], "capabilities" => %{"copied" => true, "serial" => true, "scoped_buffer" => resources},
    "supported_limits" => limits, "configured_hard_ms" => 120_000, "session_principal_policy_ref" => "contract-fixture"}
  installed = Map.new(~w(snakebridge_guest/guest.py snakebridge_guest/launch.py reflection_fixture.py), &{&1,sha.(Path.join(site,&1))})
  installed = if resources, do: installed, else: Map.put(installed,"snakebridge_application.py",sha.(application))
  runtime = %{"profile" => profile, "binding_abi" => "snakebridge.python/2", "handler" => handler, "installed_sources" => installed}
  module = if resources, do: "ReflectionDynamic", else: "ReflectionService"
  entry = %{"language" => "python", "module" => module, "profile" => "runtime", "executable" => python,
    "binding_abi" => "snakebridge.python/2", "handler" => handler, "runtime_profile" => runtime,
    "guest_transport" => "generated/reflection/" <> profile <> ".transport.json"}
  entry = if options[:windows_signing], do: Map.put(entry,"windows_signing",options[:windows_signing]), else: entry
  entry = FixtureInstallation.transport(entry,__DIR__)
  {:ok, plan} = Surface.plan([%{language: :python, module: module, runtime_profile: runtime}])
  Linked.publish("generated/reflection/" <> profile <> ".review.json", Identity.ordered_json(Surface.review(plan)))
  {:ok, [%{report: report, elixir: [], guest: []}]} = Surface.emit(plan, plan.id)
  {launcher, digest} = Linked.prepare_runtime(entry,__DIR__)
  root = Path.expand("generated/reflection/" <> profile <> "/releases")
  Linked.seal("python", launcher, digest, nil, nil, Linked.approved(report,entry,__DIR__),root)
  FixtureInstallation.leased_binding(root,"python")
  {profile, %{"releases" => root, "release_id" => Deployment.runtime_release(plan.id),
    "deployment_sha256" => File.read!(Path.join(root,"python.pin"))}}
end
Linked.publish("generated/reflection/identities.json", Identity.ordered_json(identities))
