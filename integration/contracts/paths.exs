Code.require_file("../../scripts/fixture_installation.exs", __DIR__)

defmodule ContractPaths do
  @windows match?({:win32, _}, :os.type())
  def entry(language) do
    %{"language" => language, "handler" => %{
      "allowed_access_profiles" => ["contract_bound"],
      "capabilities" => %{"copied" => true, "serial" => true, "scoped_buffer" => true},
      "supported_limits" => SnakeBridge.Compiler.Deployment.limits(),
      "configured_hard_ms" => 120_000, "session_principal_policy_ref" => "contract-fixture"},
      "guest_transport" => "generated/#{language}.transport.json"}
  end

  def python,
    do: if(@windows, do: "../../.venv/Scripts/python.exe", else: "../../.venv/bin/python")

  def relay, do: Path.expand(binary("../../../snakepit/native/target", "release/snakepit-local"))
  def observer, do: binary("../../native/target", "debug/snakebridge-rust-observer")
  def guest, do: binary("guest/target", "release/reviewed-guest")
  def semantic_oracle, do: binary("fixtures/semantic-native/target", "release/snakebridge-semantic-native")

  def startup_fixture,
    do: binary("../../../sub/native/target", "release/examples/startup_fixture")

  defp binary(root, name) do
    if @windows,
      do: Path.join(System.get_env("CARGO_TARGET_DIR") || root, name <> ".exe"),
      else: Path.join(root, name)
  end
end
