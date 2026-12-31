Mix.Task.run("app.config")
alias SnakeBridge.Foundation.{Experiment, Host, Registry}
alias SnakeBridge.Qualification.Manifest
{options, []} = OptionParser.parse!(System.argv(), strict: [case: :string, host: :string, coordinate: :string, output: :string])
true = Enum.sort(Keyword.keys(options)) == [:case, :coordinate, :host, :output]
host_path = Keyword.fetch!(options, :host)
host = Host.read!(host_path)
experiment = Keyword.fetch!(options, :case)
[coordinate] = Registry.select!(experiment, host)
true = Manifest.json!(Keyword.fetch!(options, :coordinate)) == coordinate
Experiment.run(experiment, host, host_path, Keyword.fetch!(options, :output))
