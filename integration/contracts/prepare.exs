Code.require_file("paths.exs", __DIR__)

for {lang, exe} <- [
      {"python", ContractPaths.python()},
      {"rust", ContractPaths.guest()}
    ] do
  digest = SnakeBridge.Launch.artifact!(lang, exe)
  File.write!("generated/#{lang}.sha256", digest)
  IO.puts("#{lang} executable SHA-256 #{digest}")
end
