for {lang, exe} <- [
      {"python", "../../.venv/bin/python"},
      {"rust", "guest/target/release/reviewed-guest"}
    ] do
  digest = Base.encode16(:crypto.hash(:sha256, File.read!(exe)), case: :lower)
  File.write!("generated/#{lang}.sha256", digest)
  IO.puts("#{lang} executable SHA-256 #{digest}")
end
