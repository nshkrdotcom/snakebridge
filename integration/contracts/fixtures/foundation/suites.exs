{options, []} = OptionParser.parse!(System.argv(), strict: [case: :string, host: :string, output: :string])
true = Enum.sort(Keyword.keys(options)) == ~w(case host output)a
host = SnakeBridge.Foundation.Host.read!(options[:host])
SnakeBridge.Foundation.Suite.run(options[:case], host, Path.expand(options[:output]))
