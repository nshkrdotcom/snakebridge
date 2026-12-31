Mix.Task.run("app.config")
alias SnakeBridge.Foundation.{Host, Registry, Report}
alias SnakeBridge.Qualification.{Command, Manifest, NativeTarget}
{options, []} = OptionParser.parse!(System.argv(), strict: [case: [:string, :keep], coordinate: [:string, :keep], host: [:string, :keep], output: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == [:case, :coordinate, :host, :output] and options[:case] == "Q-27"
Command.audit_root!(Path.join(Path.dirname(Path.expand(options[:output])), "commands"))
host = Host.read!(options[:host])
coordinate = Manifest.json!(options[:coordinate])
true = coordinate in Registry.select!("Q-27", host) and coordinate["owner"] == "platform"
input = Host.input!(host, "platform")
Manifest.exact!(input, ~w(schema runs))
true = input["schema"] == "snakebridge.platform-inputs/1"
required_cases = ~w(Q-09 Q-17 Q-18 Q-19 Q-20 Q-32)
true = is_list(input["runs"]) and length(input["runs"]) == length(required_cases)
sources = Map.new(host["repositories"], fn {name, repo} -> {name, repo["source_sha256"]} end)
records = for pin <- input["runs"] do
  Manifest.verify!(pin)
  report = Report.valid!(Manifest.json!(pin["path"]), Registry.required!(), Path.dirname(pin["path"]))
  true = report["selection"] in required_cases and report["state"] == "executed_passed"
  true = report["source_identity"] == sources and report["source_revisions"] == Map.new(host["repositories"], fn {name, repo} -> {name, repo["head"]} end)
  true = report["host"] == Host.identity(host) and report["seed"] == host["seed"]
  %{"selection" => report["selection"], "receipt" => pin,
    "coordinates" => Enum.map(report["results"], & &1["coordinate"]["id"])}
end
true = Enum.sort(Enum.map(records, & &1["selection"])) == Enum.sort(required_cases)
native = NativeTarget.observation!()
true = NativeTarget.classify!(native) == host["target"]
Host.verify_sources!(host)
Manifest.write!(options[:output], %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => "Q-27",
  "target" => host["target"], "state" => "executed_passed", "witnesses" => coordinate["witnesses"],
  "observations" => %{"actual_native_machine" => native, "source_owned_native_runs" => records,
    "scope" => "same native host/source/seed; exact bootstrap, SDK cancellation, transport, lease and all public matrix coordinates"},
  "cleanup" => "not_owned", "barriers" => ["actual BEAM process machine compared with native host machine",
    "each required native owner result validated with actual tool and evidence pins",
    "all native-target public matrix coordinates independently accounted"],
  "source_identity" => sources, "seed" => host["seed"]})
