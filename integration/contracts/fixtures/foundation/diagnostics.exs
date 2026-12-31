{options, []} = OptionParser.parse!(System.argv(),
  strict: [case: [:string, :keep], coordinate: [:string, :keep], host: [:string, :keep], output: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == ~w(case coordinate host output)a
true = options[:case] == "Q-28"
alias SnakeBridge.Foundation.{Host, Registry, Suite}
alias SnakeBridge.Qualification.Manifest
host = Host.read!(options[:host])
coordinate = Manifest.json!(options[:coordinate])
[expected] = Registry.select!("Q-28", host)
true = coordinate == expected
input = Host.input!(host, "diagnostics")
Manifest.exact!(input, ~w(schema))
true = input["schema"] == "snakebridge.diagnostics-inputs/1"
Suite.run("Q-28", host, Path.expand(options[:output]))
