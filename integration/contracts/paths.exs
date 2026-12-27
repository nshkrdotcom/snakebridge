defmodule ContractPaths do
  @windows match?({:win32, _}, :os.type())
  def python,
    do: if(@windows, do: "../../.venv/Scripts/python.exe", else: "../../.venv/bin/python")

  def relay, do: Path.expand(binary("../../../snakepit/native/target", "release/snakepit-local"))
  def observer, do: binary("../../native/target", "debug/snakebridge-rust-observer")
  def guest, do: binary("guest/target", "release/reviewed-guest")

  def startup_fixture,
    do: binary("../../../sub_pinned/native/target", "release/examples/startup_fixture")

  defp binary(root, name) do
    if @windows,
      do: Path.join(System.fetch_env!("CARGO_TARGET_DIR"), name <> ".exe"),
      else: Path.join(root, name)
  end
end
