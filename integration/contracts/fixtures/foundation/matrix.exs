Mix.Task.run("app.config")
Code.require_file("../../paths.exs", __DIR__)
alias SnakeBridge.Foundation.{Host, PublicSlice, SemanticHistory}
alias SnakeBridge.Qualification.Manifest
{options, []} = OptionParser.parse!(System.argv(), strict: [host: [:string, :keep], coordinate: [:string, :keep], output: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == [:coordinate, :host, :output]
host = Host.read!(Keyword.fetch!(options, :host))
coordinate = Manifest.json!(Keyword.fetch!(options, :coordinate))
input = Host.input!(host, "artifact_inputs")
entry = Map.fetch!(host["cells"], coordinate["id"])
output = Keyword.fetch!(options, :output)
source_identity = Map.new(host["repositories"], fn {name, repository} -> {name, repository["source_sha256"]} end)
actions = [%{"kind" => "retain", "bytes_hex" => "0001ff"}, %{"kind" => "alias", "index" => 0},
  %{"kind" => "size", "index" => 1}, %{"kind" => "sort", "values" => [3,-7,3,0]},
  %{"kind" => "error"}, %{"kind" => "stale", "index" => 0},
  %{"kind" => "release", "index" => 1}, %{"kind" => "size", "index" => 0}]
observations = PublicSlice.matrix(coordinate, input, entry, fn language, api, context ->
  SemanticHistory.check_context!(language, api, context, actions, host["seed"], Path.join(Path.dirname(output), "native-semantic"), source_identity)
end)
# PublicSlice returns only after the actual acquired original handle's stop has
# returned a sufficient confirmed receipt. The guest's Hello is not that proof.
report = %{"schema" => "snakebridge.foundation.assertions/1", "case_id" => coordinate["case_id"],
  "target" => host["target"], "state" => "executed_passed", "seed" => host["seed"],
  "source_identity" => source_identity,
  "witnesses" => ~w(acquired_original native_allocation copied independent_native_oracle retain borrow release stale close_scope confirmed_original_cleanup),
  "barriers" => ~w(actual_ready authoritative_native_status native_oracle_exit foreign_calls_complete original_stop_confirmed),
  "cleanup" => "complete", "observations" => observations}
Manifest.write!(output, report)
