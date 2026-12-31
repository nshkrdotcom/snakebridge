Code.require_file("paths.exs", __DIR__)
{options, []} = OptionParser.parse!(System.argv(), strict: [tool_receipt: [:string, :keep], command_output: [:string, :keep]])
true = length(options) == length(Enum.uniq_by(options, &elem(&1, 0)))
SnakeBridge.Observer.Command.configure_receipt!(Path.expand(Keyword.fetch!(options, :tool_receipt)),
  Path.expand(Keyword.fetch!(options, :command_output)))

File.mkdir_p!("generated/lib")

buffer = %{"handle" => "buffer"}
ints = %{"list" => "i64"}
rows = [
  ~w(barrier linked_fixture barrier string i64),
  ~w(pressure linked_fixture pressure i64 i64),
  ~w(nonfinite linked_fixture nonfinite i64 f64),
  ~w(wrong_type linked_fixture wrong_type i64 i64),
  ["invalid_retained", "linked_fixture", "invalid_retained", "bytes", buffer],
  ~w(sqrt math sqrt i64 f64),
  ~w(factorial math factorial i64 i64),
  ["retain", "copy", "copy", "bytes", buffer],
  ["size", "builtins", "len", buffer, "i64"],
  ["sort", "builtins", "sorted", ints, ints],
  ~w(compress zlib compress bytes bytes)
]

alias SnakeBridge.Compiler.{LinkedFrontend, Surface}
alias SnakeBridge.Observer.Linked

symbols = Enum.group_by(rows, &Enum.at(&1, 1), &Enum.at(&1, 2))

inventories =
  Linked.python_inventory(Path.expand(ContractPaths.python()), Map.keys(symbols), %{}, symbols)

declarations =
  for [_, lib, name, input, output] <- rows, into: %{}, do: {[lib, name], {[input], output}}

names = for [name, lib, symbol, _, _] <- rows, into: %{}, do: {[lib, symbol], name}

python =
  LinkedFrontend.library(:python, "PyExample", inventories, %{
    types: declarations,
    conversions: %{
      ["linked_fixture", "invalid_retained"] => :retain,
      ["copy", "copy"] => :retain,
      ["builtins", "len"] => :borrow,
      ["builtins", "sorted"] => :list,
      ["zlib", "compress"] => "copy_bytes"
    },
    rename: names
  })
  |> Map.put(:preferred, Map.keys(names))

observer = Path.expand(ContractPaths.observer())

modules = Linked.rust_inventory(observer, Path.expand("guest/Cargo.toml"), ~w(numbers hex_facade))

rust =
  LinkedFrontend.library(:rust, "RustExample", modules, %{
    "numbers::retain" => :retain,
    "numbers::size" => :borrow
  })
  |> Map.put(:preferred, [
    "hex_facade::encode"
    | Enum.map(
        ~w(square order invert join retain size barrier pressure nonfinite),
        &("numbers::" <> &1)
      )
  ])

libraries = for spec <- [python, rust] do
  entry = ContractPaths.entry(to_string(spec.language)) |> FixtureInstallation.transport(__DIR__)
  Map.put(spec, :deployment_policy, %{"handler" => entry["handler"], "binding_abi" => "snakebridge.owned/3"})
end
{:ok, plan} = Surface.plan(libraries)
# This fixture's explicit declarations and reviewed selection are source owned.
# Persist the complete review before exact-pin emission for host inspection.
Linked.publish("generated/review.json", SnakeBridge.Compiler.Identity.ordered_json(Surface.review(plan)))
{:ok, builds} = Surface.emit(plan, plan.id)

for %{report: %{language: lang} = report, elixir: [wrapper], guest: [exports | native]} <- builds do
  Linked.publish("generated/#{lang}.report.json", SnakeBridge.Compiler.Identity.ordered_json(report))
  Linked.publish("generated/lib/#{lang}.ex", wrapper.source)
  Linked.publish("generated/#{lang}.json", exports.source)
  for file <- native, do: Linked.publish("guest/src/main.rs", file.source)
end
