Code.require_file("paths.exs", __DIR__)

for {lang, exe} <- [
      {"python", ContractPaths.python()},
      {"rust", ContractPaths.guest()}
    ] do
  digest = SnakeBridge.Launch.artifact!(lang, exe)
  SnakeBridge.Observer.Linked.seal(lang, Path.expand(exe), digest, "generated/lib/#{lang}.ex",
    "generated/#{lang}.json", if(lang == "rust", do: "guest/src/main.rs", else: "../../python/src/snakebridge_guest/linked.py"))
  IO.puts("#{lang} executable SHA-256 #{digest}")
end
