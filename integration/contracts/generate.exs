Code.require_file("paths.exs", __DIR__)

File.mkdir_p!("generated/lib")

rows = [
  ~w(barrier linked_fixture barrier string i64),
  ~w(pressure linked_fixture pressure i64 i64),
  ~w(nonfinite linked_fixture nonfinite i64 float),
  ~w(wrong_type linked_fixture wrong_type i64 i64),
  ~w(invalid_retained linked_fixture invalid_retained bytes handle),
  ~w(sqrt math sqrt i64 float),
  ~w(factorial math factorial i64 i64),
  ~w(retain builtins bytearray bytes handle),
  ~w(size builtins len handle i64),
  ~w(sort builtins sorted list list),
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
      ["builtins", "len"] => :borrow,
      ["builtins", "sorted"] => :list,
      ["zlib", "compress"] => "copy_bytes"
    },
    rename: names,
    constructors: [["builtins", "bytearray"]]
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
        ~w(square order invert retain size barrier pressure nonfinite),
        &("numbers::" <> &1)
      )
  ])

{:ok, builds} = Surface.generate([python, rust])

for %{report: %{language: lang}, elixir: [wrapper], guest: [exports | native]} <- builds do
  Linked.publish("generated/lib/#{lang}.ex", wrapper.source)
  Linked.publish("generated/#{lang}.json", exports.source)
  for file <- native, do: Linked.publish("guest/src/main.rs", file.source)
end
