Mix.Task.run("app.config")
alias SnakeBridge.Foundation.{Host, Registry}
alias SnakeBridge.Qualification.{Command, Manifest}
{options, []} = OptionParser.parse!(System.argv(), strict: [case: [:string, :keep], coordinate: [:string, :keep], host: [:string, :keep], output: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == [:case, :coordinate, :host, :output] and options[:case] == "Q-32"
Command.audit_root!(Path.join(Path.dirname(Path.expand(options[:output])), "commands"))
host = Host.read!(options[:host])
coordinate = Manifest.json!(options[:coordinate])
true = coordinate in Registry.select!("Q-32", host) and coordinate["owner"] == "external"
input = Host.input!(host, "packages")
Manifest.exact!(input, ~w(artifacts results repositories))
Manifest.verify!(input["artifacts"])
Manifest.verify!(input["results"])
for {name, repository} <- host["repositories"] do
  true = Path.expand(Path.join(input["repositories"], name)) == Path.expand(repository["root"])
end
root = Path.dirname(options[:output])
cwd = Path.join(host["repositories"]["snakepit"]["root"], "integration/contracts")
command = Command.run(Host.tool!(host, "mix"), ["snakepit.packages", "check-result",
  "--artifacts", input["artifacts"]["path"], "--results", input["results"]["path"],
  "--repositories", input["repositories"]], cwd, host["watchdogs"]["tool_ms"], 4_194_304,
  [{"MIX_ENV", "test"}])
Manifest.write!(Path.join(root, "source-join-command.json"), Map.delete(command, :output))
File.write!(Path.join(root, "source-join-command.log"), command.output, [:exclusive])
true = command.status == "passed" and command.cleanup == "root_exit_observed"
joined = command.output |> String.split("\n", trim: true) |> List.last() |> Manifest.decode!()
true = joined["schema"] == "snake.packages.result-check/1" and joined["state"] == "recorded_execution_verified"
artifacts = Manifest.json!(input["artifacts"]["path"])
true = Map.new(artifacts["source_identities"], fn {name, source} -> {name, source["source_sha256"]} end) ==
  Map.new(host["repositories"], fn {name, source} -> {name, source["source_sha256"]} end)
worker = Manifest.json!(input["results"]["path"])
true = worker["native"]["target"] == host["target"]
[graph] = Enum.filter(worker["results"], &(&1["graph"] == "external-service"))
source = Path.expand("../../lib/foundation/public_slice.ex", __DIR__)
true = graph["public_slice_sha256"] == Manifest.hash(Manifest.bytes!(source))
actual = graph["witness_result"]
true = actual["schema"] == "snakebridge.artifact-result/1" and actual["status"] == "passed" and actual["graph"] == "external-service"
receipt = graph["witness_command"]
true = receipt["state"] == "exited" and receipt["exit"] == 0 and receipt["root_exit_observed"] == true
true = receipt["output_complete"] == true and receipt["owner_down_observed"] == true
true = Enum.sort(Enum.map(actual["observations"], & &1["observations"]["language"])) == ~w(python rust)
[session] = Enum.filter(actual["observations"], &(&1["observations"]["language"] == coordinate["language"]))
facts = session["observations"]
true = facts["no_sub"] == true and facts["ownership"] == "attached_external"
true = session["process_custody"] == "external_owner" and session["process_cessation"] == "not_asserted"
cleanup = session["conversation_cleanup"]
true = cleanup["state"] == "complete" and cleanup["protocol_cleanup"] == "complete"
true = cleanup["local_effect_owners"] == "actual_down_observed" and cleanup["unresolved_cleanup_count"] == 0
true = Enum.all?(cleanup["pending_effects"], fn {_, count} -> count == 0 end)
carrier = facts["carrier"]
true = carrier["kind"] == "tls" and carrier["role"] == "dial" and carrier["protocol"] == "TLS1.3"
true = carrier["authentication"] == "mutual" and carrier["alpn"] == "snakepit-guest/4"
true = carrier["endpoint_host"] != carrier["peer_name"]
ids = Enum.map(facts["calls"], & &1["id"])
true = ~w(copied retain borrow release stale close_scope) -- ids == []
Host.verify_sources!(host)
Manifest.write!(options[:output], %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => "Q-32",
  "target" => host["target"], "state" => "executed_passed", "witnesses" => coordinate["witnesses"],
  "observations" => %{"recorded_detached_execution" => session, "source_join" => joined,
    "worker_results" => input["results"], "artifacts" => input["artifacts"],
    "public_slice_sha256" => graph["public_slice_sha256"], "worker_reexecuted" => false},
  "cleanup" => "not_owned", "barriers" => ["detached worker source exclusion and no Sub closure asserted",
    "mutual TLS admitted before generated operations", "actual protocol cleanup and local owner DOWN observed",
    "all thirteen detached graph results joined to unchanged current source"],
  "source_identity" => Map.new(host["repositories"], fn {name, repo} -> {name, repo["source_sha256"]} end), "seed" => host["seed"]})
