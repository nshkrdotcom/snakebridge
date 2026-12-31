Code.require_file("../scripts/fixture_installation.exs", __DIR__)

defmodule ExamplePaths do
  @windows match?({:win32, _}, :os.type())
  @libraries JSON.decode!(File.read!(Path.join(__DIR__, "libraries.json")))
  def library(language), do: Enum.find(@libraries, &(&1["language"] == language))

  def windows?, do: @windows
  def relay, do: binary("../../snakepit/native/target", "release/snakepit-local")

  defp binary(root, name) do
    target = System.get_env("CARGO_TARGET_DIR") || Path.expand(root, __DIR__)
    Path.expand(name <> if(@windows, do: ".exe", else: ""), target)
  end
end
