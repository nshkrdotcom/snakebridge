defmodule MarkdownPaths do
  @windows match?({:win32, _}, :os.type())
  def windows?, do: @windows
  def python, do: if(@windows, do: ".venv/Scripts/python.exe", else: ".venv/bin/python")
  def target, do: System.get_env("CARGO_TARGET_DIR") || Path.expand("_build/native", __DIR__)
  def binary(name), do: Path.expand(name <> if(@windows, do: ".exe", else: ""), target())
end
