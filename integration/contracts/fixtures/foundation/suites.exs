{options, []} = OptionParser.parse!(System.argv(), strict: [case: [:string, :keep], host: [:string, :keep], output: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == ~w(case host output)a
SnakeBridge.Qualification.Command.audit_root!(Path.join(Path.dirname(Path.expand(options[:output])), "commands"))
host = SnakeBridge.Foundation.Host.read!(options[:host])
SnakeBridge.Foundation.Suite.run(options[:case], host, Path.expand(options[:output]))
