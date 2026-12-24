defmodule MarkdownPaths do
  @windows match?({:win32, _}, :os.type())
  def windows?, do: @windows
  def python, do: if(@windows, do: ".venv/Scripts/python.exe", else: ".venv/bin/python")
  def observer, do: binary("../native/target", "debug/snakebridge-rust-observer")
  def relay, do: binary("../../snakepit/native/target", "release/snakepit-local")
  def guest, do: binary("rust/target", "release/markdown-guest")

  defp binary(root, name) do
    target = System.get_env("CARGO_TARGET_DIR") || Path.expand(root, __DIR__)
    Path.expand(name <> if(@windows, do: ".exe", else: ""), target)
  end
end
