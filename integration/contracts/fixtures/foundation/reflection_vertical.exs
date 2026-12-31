Mix.Task.run("app.config")
Code.require_file("../../paths.exs", __DIR__)
alias SnakeBridge.Foundation.{Host, PublicSlice, ReflectionHistory, Registry}
alias SnakeBridge.Qualification.{Command, Manifest}
alias Snakepit.Core.{Principal, Target}
{options, []} = OptionParser.parse!(System.argv(), strict: [case: [:string, :keep], coordinate: [:string, :keep], host: [:string, :keep], output: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == [:case, :coordinate, :host, :output] and options[:case] == "Q-32"
Command.audit_root!(Path.join(Path.dirname(Path.expand(options[:output])), "commands"))
host = Host.read!(options[:host])
coordinate = Manifest.json!(options[:coordinate])
true = coordinate in Registry.select!("Q-32", host) and coordinate["owner"] == "reflection_vertical"
input = Host.input!(host, "reflection")
Manifest.exact!(input, ~w(schema sessions))
true = input["schema"] == "snakebridge.reflection-inputs/1" and is_map(input["sessions"])
allowed = Registry.required!()["coordinates"] |> Enum.filter(&(&1["owner"] == "reflection_vertical")) |> Enum.map(& &1["id"])
true = Enum.all?(Map.keys(input["sessions"]), &(&1 in allowed))
entry = Map.fetch!(input["sessions"], coordinate["id"])
Manifest.exact!(entry, ~w(id profile principal channel transport_config grant_ms))
Manifest.exact!(entry["profile"], ~w(language digest exports manifest manifest_sha256 binding))
Manifest.exact!(entry["principal"], ~w(kind subject tenant delegation_id))
true = entry["profile"]["language"] == "python" and entry["channel"]["kind"] == coordinate["carrier"]
profile = PublicSlice.profile(entry["profile"])
{:ok, resolved} = SnakeBridge.Launch.resolve(profile)
true = resolved.binding_abi == "snakebridge.python/2" and resolved.access_profile == "trusted_dynamic" and resolved.entries == []
manifest = Manifest.json!(profile.manifest)
library = Path.expand("../python/reflection_fixture.py", __DIR__)
true = manifest["environment"]["files"]["reflection_fixture.py"] == Manifest.hash(Manifest.bytes!(library))
# The independently exercised authenticated one-use fixture must use the exact
# SDK implementations embedded by this approved installed runtime descriptor.
for {repository, package} <- [{"snakebridge", "snakebridge_guest"}, {"snakepit", "snakepit_guest"}] do
  root = Path.join(host["repositories"][repository]["root"], "python/src/" <> package)
  for source <- Path.wildcard(Path.join(root, "*.py")) do
    relative = package <> "/" <> Path.basename(source)
    true = manifest["environment"]["files"][relative] == Manifest.hash(Manifest.bytes!(source))
  end
end
sources = Map.new(host["repositories"], fn {name, repo} -> {name, repo["source_sha256"]} end)
output = Path.dirname(options[:output])
actions = [%{"kind" => "box", "values" => [1]}, %{"kind" => "cursor", "values" => [2]},
  %{"kind" => "kwargs", "omit" => true, "value" => nil, "pairs" => [["omega", 2], ["alpha", 1]]},
  %{"kind" => "kwargs", "omit" => false, "value" => nil, "pairs" => [["alpha", 1], ["omega", 2]]}] ++
  Enum.map(~w(bigint bytes tuple dict set frozenset nan), &%{"kind" => "rich", "name" => &1}) ++
  [%{"kind" => "alias", "index" => 0}, %{"kind" => "append", "index" => 1, "value" => 3},
   %{"kind" => "attr", "index" => 0}, %{"kind" => "next", "index" => 0},
   %{"kind" => "next", "index" => 0}, %{"kind" => "next", "index" => 0},
   %{"kind" => "release", "index" => 0}, %{"kind" => "attr", "index" => 1}, %{"kind" => "error"}]
run = fn context -> ReflectionHistory.check_context!(context, actions, host["seed"],
  Path.join(output, "reflection-history"), sources, Host.tool!(host, "python")) end
{:ok, _} = Application.ensure_all_started(:snakebridge)
observation = case coordinate["ownership"] do
  "owned" ->
    true = entry["channel"] == %{"kind" => "stdio"} and entry["transport_config"] == %{} and is_nil(entry["grant_ms"])
    {:local, binding_path} = profile.binding
    binding = Manifest.json!(binding_path)
    transport = Manifest.json!(binding["guest_transport"])
    true = transport["kind"] == "managed" and transport["bootstrap"] == true and transport["qualified_linked_custody"] == true
    {:ok, _} = Application.ensure_all_started(:snakepit_sub)
    {:ok, pid} = SnakeBridge.Direct.start_link(id: entry["id"], profile: profile,
      principal: entry["principal"], custody: %{provider: Snakepit.Sub.Binding},
      admission_policy: ReflectionHistory.policy(resolved, entry["principal"]))
    try do
      :ok = SnakeBridge.Direct.await_ready(pid, 10_000)
      {:ok, context} = SnakeBridge.Direct.context(pid)
      actual = run.(context)
      {:ok, proof} = SnakeBridge.Direct.stop(pid)
      {:confirmed, containment} = proof.cleanup
      true = containment in [:strong, :group, :root]
      %{"history" => actual, "ownership" => "owned", "original_cleanup" => %{"state" => "confirmed", "containment" => to_string(containment)}}
    after
      if Process.alive?(pid), do: {:ok, %{cleanup: {:confirmed, _}}} = SnakeBridge.Direct.stop(pid)
    end
  "attached" ->
    true = entry["principal"]["kind"] == "authenticated"
    {:carrier, Snakepit.Carrier.TLS, tls} = channel = PublicSlice.channel(entry["channel"])
    true = tls.role == :dial and Snakepit.Carrier.TLS.valid_spec?(tls)
    {:ok, _, numeric} = Snakepit.Carrier.TLS.numeric(tls.endpoint_host)
    {:error, :numeric_address_required} = Snakepit.Carrier.TLS.numeric(tls.peer_name)
    true = is_integer(entry["grant_ms"]) and entry["grant_ms"] in 10_000..120_000
    principal = struct!(Principal, kind: :authenticated, subject: entry["principal"]["subject"],
      tenant: entry["principal"]["tenant"], delegation_id: entry["principal"]["delegation_id"])
    hello = %{id: entry["id"], digest: resolved.deployment, release: resolved.release, catalog: nil,
      handler: resolved.handler, principal: entry["principal"], access_profile: "trusted_dynamic", grant_ms: entry["grant_ms"]}
    target = %Target{authority_id: "reflection-external", selector: {:worker, entry["id"]}}
    opts = [id: entry["id"], authority_id: target.authority_id, binding: Snakepit.Binding.Guest,
      binding_options: %{profile: hello, channel: channel, transport_config: PublicSlice.credentials(entry["transport_config"])},
      ownership: :attached, admission_mode: :trusted_dynamic,
      principal_resolver: fn _ -> {:ok, principal} end,
      admission_policy: ReflectionHistory.policy(resolved, entry["principal"])]
    result = PublicSlice.attached(opts, target, run)
    %{"history" => result.observations, "ownership" => "attached",
      "conversation_cleanup" => result.conversation_cleanup, "process_custody" => result.process_custody,
      "process_cessation" => result.process_cessation,
      "carrier" => %{"kind" => "tls", "role" => "dial", "endpoint_host" => numeric, "peer_name" => tls.peer_name}}
end
suite_output = Path.join(output, "authenticated-python.json")
source = Path.expand("python_suites.py", __DIR__)
command = Command.run(Host.tool!(host, "python"), ["-I", "-B", source, "--bridge", host["repositories"]["snakebridge"]["root"],
  "--pit", host["repositories"]["snakepit"]["root"], "--output", suite_output], File.cwd!(), 30_000, 4_194_304,
  [{"SNAKEPIT_TEST_OPENSSL", Host.tool!(host, "openssl")}])
File.write!(Path.join(output, "authenticated-python.log"), command.output, [:exclusive])
Manifest.write!(Path.join(output, "authenticated-python-command.json"), Map.delete(command, :output))
true = command.status == "passed" and command.cleanup == "root_exit_observed"
suite = Manifest.json!(suite_output)
true = suite["schema"] == "snakebridge.foundation.python/1" and suite["state"] == "executed_passed"
true = suite["skipped"] == 0 and suite["failures"] == 0
true = suite["source_unchanged"] == true and suite["python_executable_sha256"] == host["tools"]["python"]["sha256"]
one_use = Enum.filter(suite["tests"], &String.ends_with?(&1["id"], ".test_trusted_dynamic_tls_history_matches_independent_native_and_one_use"))
true = length(one_use) == 1 and hd(one_use)["state"] == "passed"
Host.verify_sources!(host)
Manifest.write!(options[:output], %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => "Q-32",
  "target" => host["target"], "state" => "executed_passed", "witnesses" => coordinate["witnesses"],
  "observations" => %{"public_reflection" => observation, "authenticated_one_use" => Manifest.commitment!(suite_output)},
  "cleanup" => if(coordinate["ownership"] == "owned", do: "complete", else: "not_owned"),
  "barriers" => ["approved runtime descriptor and every installed SDK source pin verified",
    "actual authenticated session ready before scope and foreign import", "independent native oracle completed before comparison",
    "same session rich values, ordered omission, receiver aliases, terminal cursor and scope close observed",
    "original ownership-specific cleanup completed", "second factory use refused in fresh authenticated SDK process"],
  "source_identity" => sources, "seed" => host["seed"]})
