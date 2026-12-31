# Fixed public-workflow consumer. Invoke after the actual examples generation
# commands; this does not resolve dependencies or create a different example.
Code.require_file("paths.exs", __DIR__)
Code.require_file("render.ex", __DIR__)
{options, []} = OptionParser.parse!(System.argv(), strict: [output: :string, target: :string, seed: :integer])
true = Enum.sort(Keyword.keys(options)) == [:output, :seed, :target]
output = Keyword.fetch!(options, :output)
true = Path.type(output) == :absolute and not File.exists?(output)
{:ok, _} = Application.ensure_all_started(:snakebridge)
{:ok, _} = Application.ensure_all_started(:snakepit_sub)
{:ok, native} = SubCore.Host.Artifact.installed(:sub, "subd")
true = native.target == Keyword.fetch!(options, :target) and native.variant == "full"
cases = Render.qualify(:stdio)
true = length(cases) == 6
for result <- cases do
  expected = if result.sample == "concurrent", do: 3, else: 1
  true = length(result.cleanup) == expected
  true = Enum.all?(result.cleanup, &(&1.cleanup == "confirmed" and &1.root_exit == 0))
end
receipt = %{schema: "snakebridge.examples.assertions/1", target: native.target,
  seed: Keyword.fetch!(options, :seed), state: "executed_passed", cases: cases,
  native: Map.take(native, [:product, :variant, :target, :sha256, :manifest_sha256]),
  source_sha256: Base.encode16(:crypto.hash(:sha256, File.read!(Path.join(__DIR__, "render.ex"))), case: :lower)}
File.write!(output, JSON.encode!(receipt), [:exclusive])
