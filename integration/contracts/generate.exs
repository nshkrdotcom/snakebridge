Code.require_file("paths.exs", __DIR__)

File.mkdir_p!("generated/lib")

rows = [
  ~w(barrier linked_fixture barrier i64 i64),
  ~w(pressure linked_fixture pressure i64 i64),
  ~w(sqrt math sqrt i64 float),
  ~w(factorial math factorial i64 i64),
  ~w(retain builtins bytearray bytes handle),
  ~w(size builtins len handle i64),
  ~w(sort builtins sorted list list),
  ~w(compress zlib compress bytes bytes)
]

evidence = SnakeBridge.Observer.Linked.python(Path.expand(ContractPaths.python()), rows)
{source, exports} = SnakeBridge.Compiler.Linked.compile("PyExample", "python", rows, evidence)

SnakeBridge.Observer.Linked.publish("generated/lib/python.ex", source)
SnakeBridge.Observer.Linked.publish("generated/python.json", exports)
observer = Path.expand(ContractPaths.observer())

numbers =
  SnakeBridge.Observer.Linked.rust(
    observer,
    "fixtures/numbers/src/lib.rs",
    "numbers",
    ~w(square order invert retain size barrier pressure)
  )

hex =
  SnakeBridge.Observer.Linked.rust(observer, "fixtures/hex_facade/lib.rs", "hex_facade", [
    "encode"
  ])

{rust, table, main} =
  SnakeBridge.Compiler.Linked.rust("RustExample", Map.merge(numbers, hex), %{
    "numbers::retain" => :retain,
    "numbers::size" => :borrow
  })

SnakeBridge.Observer.Linked.publish("generated/lib/rust.ex", rust)
SnakeBridge.Observer.Linked.publish("generated/rust.json", table)
SnakeBridge.Observer.Linked.publish("guest/src/main.rs", main)
