lane_path = Path.expand("../lib/snake_bridge/command_lane.ex", __DIR__)
owner_path = Path.expand("../lib/snake_bridge/command_owner.ex", __DIR__)
{:defmodule, _, [_, [do: lane_body]]} = Code.string_to_quoted!(File.read!(lane_path))
{:defmodule, _, [_, [do: owner_body]]} = Code.string_to_quoted!(File.read!(owner_path))
for {lane, owner} <- [
  {SnakeBridge.Observer.DeadlineLaneFixture, SnakeBridge.Observer.DeadlineOwnerFixture},
  {SnakeBridge.Observer.ReceiptLaneFixture, SnakeBridge.Observer.ReceiptOwnerFixture},
  {SnakeBridge.Observer.PythonReceiptLaneFixture, SnakeBridge.Observer.PythonReceiptOwnerFixture}
] do
  Module.create(lane, lane_body, Macro.Env.location(__ENV__))
  body = Macro.prewalk(owner_body, fn
    {:__aliases__, meta, [:SnakeBridge, :Observer, :CommandLane]} ->
      {:__aliases__, meta, Module.split(lane) |> Enum.map(&String.to_atom/1)}
    node -> node
  end)
  Module.create(owner, body, Macro.Env.location(__ENV__))
end

defmodule SnakeBridge.Observer.CommandRetirementTest do
  use ExUnit.Case, async: true
  @moduletag timeout: 30_000

  defp directory do
    root = Path.join(System.tmp_dir!(), "bridge-retirement-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower))
    File.mkdir!(root)
    root
  end
  defp python!, do: System.find_executable(if(match?({:win32, _}, :os.type()), do: "python.exe", else: "python3.13")) ||
    raise("actual Python3.13 required")

  test "a logical deadline retains the original Port until exact child exit and EOF" do
    lane = SnakeBridge.Observer.DeadlineLaneFixture
    owner_module = SnakeBridge.Observer.DeadlineOwnerFixture
    root = directory()
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, packet: :raw, ip: {127,0,0,1}])
    {:ok, {{127,0,0,1}, port_number}} = :inet.sockname(listener)
    parent = self()
    program = "import socket,sys; assert sys.version_info >= (3,13); s=socket.create_connection(('127.0.0.1',int(sys.argv[1]))); s.sendall(b'H'); assert s.recv(1)==b'R'; print('retired',flush=True)"
    caller = Task.async(fn -> owner_module.run(python!(), ["-I", "-B", "-c", program, Integer.to_string(port_number)],
      cd: root, audit: root, timeout: 2500, observer: parent) end)
    assert_receive {:snakebridge_observer_command, _ref, :acquired, original_owner, pid}, 5000
    owner_monitor = Process.monitor(original_owner)
    {:ok, socket} = :gen_tcp.accept(listener, 5000)
    {:ok, "H"} = :gen_tcp.recv(socket, 1, 5000)
    logical = Task.await(caller, 5000)
    assert logical.state == "deadline" and not logical.root_exit_observed
    assert Process.alive?(original_owner)
    {:links, links} = Process.info(original_owner, :links)
    [native] = Enum.filter(links, &is_port/1)
    assert Port.info(native, :os_pid) == {:os_pid, pid}
    assert %{fenced: true, outstanding: 1} = lane.snapshot()
    assert_raise ArgumentError, fn -> lane.reserve!(:command, %{command_id: "replacement"}, now() + 1000) end
    :ok = :gen_tcp.send(socket, "R")
    assert_receive {:DOWN, ^owner_monitor, :process, ^original_owner, :normal}, 5000
    final = root |> Path.join(logical.command_id <> ".final.json") |> File.read!() |> JSON.decode!()
    assert final["root_exit_observed"] and final["output_complete"] and final["native_retirement_verified"]
    assert final["os_pid"] == pid and final["state"] == "deadline"
    assert logical.state == "deadline" and not logical.root_exit_observed
    assert lane.snapshot().fenced
    :gen_tcp.close(socket)
    :gen_tcp.close(listener)
  end

  test "helper exit with a missing nested owner receipt cannot free the original admission" do
    lane = SnakeBridge.Observer.ReceiptLaneFixture
    owner = SnakeBridge.Observer.ReceiptOwnerFixture
    root = directory()
    result = owner.run(python!(), ["-I", "-B", "-c", "print('helper-exited-without-child-receipt')"],
      cd: root, audit: root, timeout: 5000,
      retirement_check: fn native ->
        SnakeBridge.Observer.NativeOwnership.verify!(Path.join(root, "absent-native-owner.json"), native.os_pid, %{}, 5000)
      end)
    assert result.state == "owner_failed" and result.owner_down_observed
    assert %{fenced: true, outstanding: 1} = lane.snapshot()
    assert_raise ArgumentError, fn -> lane.reserve!(:command, %{command_id: "replacement"}, now() + 1000) end
    assert File.regular?(Path.join(root, result.command_id <> ".acquired.json"))
    refute File.exists?(Path.join(root, result.command_id <> ".final.json"))
  end

  test "an exited Python helper with an unknown nested receipt remains charged" do
    lane = SnakeBridge.Observer.PythonReceiptLaneFixture
    owner = SnakeBridge.Observer.PythonReceiptOwnerFixture
    root = directory()
    # Deliberately invalid parser input, never a positive native receipt.
    receipt = Path.join(root, "invalid-python-owner.json")
    File.write!(receipt, JSON.encode!(%{"schema" => "unknown", "owner_pid" => 1}), [:exclusive])
    result = owner.run(python!(), ["-I", "-B", "-c", "print('original-helper-exited')"],
      cd: root, audit: root, timeout: 5000,
      retirement_check: fn native ->
        SnakeBridge.Observer.PythonOwnership.verify!(receipt, native.os_pid, %{}, %{}, 5000, 1)
      end)
    assert result.state == "owner_failed" and result.owner_down_observed
    assert %{fenced: true, outstanding: 1} = lane.snapshot()
    assert_raise ArgumentError, fn -> lane.reserve!(:command, %{command_id: "replacement"}, now() + 1000) end
    assert File.regular?(Path.join(root, result.command_id <> ".acquired.json"))
    refute File.exists?(Path.join(root, result.command_id <> ".final.json"))
  end
  defp now, do: System.monotonic_time(:millisecond)
end
