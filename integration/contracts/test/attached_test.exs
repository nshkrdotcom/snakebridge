defmodule Reference.AttachedTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Lite
  @moduletag :attached
  @tag :tmp_dir
  test "B3 wrong bearer fails closed and the authorized client reaches the same guest", %{tmp_dir: dir} do
    host = start_supervised!({DynamicSupervisor, strategy: :one_for_one})
    relative = if match?({:win32, _}, :os.type()), do: "Scripts/python.exe", else: "bin/python"
    python = Path.expand("../../../.venv/" <> relative, __DIR__)
    good = Path.join(dir, "valid")
    bad = Path.join(dir, "wrong")
    secret = Base.url_encode64(:crypto.strong_rand_bytes(32))
    wrong = Base.url_encode64(:crypto.strong_rand_bytes(32))
    File.write!(good, secret)
    File.write!(bad, wrong)
    {:ok, paths} = SnakeBridge.Guest.python_paths()
    args = ["-I", Path.expand("../fixtures/attached.py", __DIR__), good, Reference.Routes.paths().table | paths]
    port = Port.open({:spawn_executable, String.to_charlist(python)},
      [:binary, :exit_status, {:line, 2048}, args: Enum.map(args, &String.to_charlist/1)])
    assert_receive {^port, {:data, {:eol, line}}}, 15_000
    endpoint = String.trim(line)
    assert endpoint =~ ~r/^127\.0\.0\.1:[0-9]+$/
    {:ok, catalog} = SnakeBridge.Authority.catalog("python", "attached", [Reference.Python])
    admit = fn request, authority, access ->
      bindings = Reference.Python.__snakebridge_bindings__()
      {:ok,
       %Snakepit.Core.Admission.Evidence{authority: authority, deployment_id: "attached", isolation: :external, bindings: bindings},
       %Snakepit.Core.Admission.Grant{authority: authority, deployment_id: "attached", request: request, access: access}}
    end
    connect = fn token ->
      Lite.connect(host, :python, id: "attached", custody: :attached, catalog: catalog, admission_policy: admit,
        binding_options: [endpoint: endpoint, worker_id: "attached", token_file: token,
                          insecure_loopback: true])
    end
    assert {:error, failure} = connect.(bad)
    refute String.contains?(inspect(failure), [secret, wrong])
    assert {:ok, client} = connect.(good)
    assert %{status: :completed, value: "λ"} = Reference.Python.echo(client.context, ["λ"], %{})
    assert :ok = Lite.stop(client)
    Port.command(port, "x")
    assert_receive {^port, {:exit_status, 0}}, 10_000
  end
end
