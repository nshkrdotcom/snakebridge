Mix.Task.run("app.config")
Code.require_file("../live.exs", __DIR__)
alias SnakeBridge.Foundation.{Host, PublicConsumers}
alias SnakeBridge.Qualification.Manifest
{options, []} = OptionParser.parse!(System.argv(), strict: [host: :string, output: :string])
true = Enum.sort(Keyword.keys(options)) == [:host, :output]
host = Host.read!(Keyword.fetch!(options, :host))
output = Keyword.fetch!(options, :output)
true = Path.type(output) == :absolute and not File.exists?(output)
observed = PublicConsumers.run()
Host.verify_sources!(host)
Manifest.write!(output, %{"schema" => "snakebridge.public-consumers.assertions/1",
  "target" => host["target"], "seed" => host["seed"], "state" => "executed_passed",
  "observations" => observed["observations"], "cleanup" => observed["cleanup"]})
