# Strict artifact-capsule loader. Both this script and its sole module source
# are copied and pinned by the DIST-C05 coordinator; no live-source fallback.
Mix.Task.run("app.config")
{options, []} = OptionParser.parse!(System.argv(), strict: [graph: [:string, :keep], inputs: [:string, :keep],
  public_slice: [:string, :keep], public_slice_sha256: [:string, :keep]])
true = Enum.sort(Keyword.keys(options)) == [:graph, :inputs, :public_slice, :public_slice_sha256]
source = Keyword.fetch!(options, :public_slice)
true = Path.type(source) == :absolute
{:ok, %{type: :regular, size: size}} = File.lstat(source)
true = size in 1..1_048_576
bytes = File.read!(source)
true = byte_size(bytes) == size
true = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower) == Keyword.fetch!(options, :public_slice_sha256)
loaded = Code.require_file(source)
true = is_list(loaded) and Enum.any?(loaded, fn {module, _} -> module == SnakeBridge.Foundation.PublicSlice end)
path = Keyword.fetch!(options, :inputs)
{:ok, %{type: :regular, size: input_size}} = File.lstat(path)
true = input_size in 1..4_194_304
input_bytes = File.read!(path)
true = byte_size(input_bytes) == input_size
{input, _, ""} = :json.decode(input_bytes, nil, %{null: nil,
  object_start: fn _ -> %{} end,
  object_push: fn key, value, acc -> false = Map.has_key?(acc, key); Map.put(acc, key, value) end,
  object_finish: fn value, acc -> {value, acc} end})
result = SnakeBridge.Foundation.PublicSlice.run(Keyword.fetch!(options, :graph), input)
IO.puts(JSON.encode!(result))
