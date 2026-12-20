defmodule Reference.ManagedTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.{Lite, Runtime, Context}
  alias Snakepit.Core.{Handle, Value.Bytes}
  alias Reference.{Python, Rust}
  @moduletag timeout: 90_000
  @moduletag :managed
  @moduletag :tmp_dir

  setup do
    %{host: start_supervised!({DynamicSupervisor, strategy: :one_for_one})}
  end

  defp connect(host, language, id, extra \\ []) do
    suffix = if match?({:win32, _}, :os.type()), do: ".exe", else: ""
    executable = case language do
      :rust -> Path.expand("../stage/reference_guest" <> suffix, __DIR__)
      :python ->
        relative = if suffix == "", do: "bin/python", else: "Scripts/python.exe"
        Path.expand("../../../.venv/" <> relative, __DIR__)
    end
    bindings = if language == :rust, do: Rust, else: Python
    opts = Keyword.merge([id: id, executable: executable, admission_policy: &admit(bindings, &1, &2)], extra)
    opts = if language == :python, do: Keyword.put(opts, :module_roots, [Path.expand("../fixtures", __DIR__)]), else: opts
    assert {:ok, client} = Lite.connect(host, language, opts)
    client
  end

  defp admit(bindings, request, authority) do
    alias Snakepit.Core.Admission
    interfaces = bindings.__snakebridge_interfaces__()
    {:ok,
     %Admission.Evidence{authority: authority, deployment_id: "reference", isolation: :external, interfaces: interfaces},
     %Admission.Grant{authority: authority, deployment_id: "reference", request: request}}
  end

  test "B2 two independent instances per language preserve values and identities", %{host: host} do
    clients = for n <- 1..2, lang <- [:python, :rust], do: {lang, connect(host, lang, "#{lang}-#{n}")}
    calls = for {lang, client} <- clients do
      Task.async(fn ->
        case lang do
          :python -> Python.echo(client.context, ["λ"], %{})
          :rust -> Rust.echo(client.context, "λ")
        end
      end)
    end
    replies = Task.await_many(calls, 15_000)
    for r <- replies do
      assert %{status: :completed, value: "λ", error: nil} = r
      assert r.trace.trace_id =~ ~r/^[0-9a-f]{32}$/
      assert r.trace.span_id =~ ~r/^[0-9a-f]{16}$/
    end
    for key <- [& &1.request_id, & &1.attempt_id, & &1.trace.trace_id, & &1.worker.incarnation_id] do
      assert length(Enum.uniq_by(replies, key)) == 4
    end
    [{_, a}, {_, b}, {_, c}, _] = clients
    assert :ok = Lite.stop(a)
    assert %{value: "omitted"} = Python.describe(c.context, [], %{})
    assert %{value: "none", status: :completed} = Python.describe(c.context, [], %{"value" => nil})
    bytes = %Bytes{data: <<0, 255, 0>>}
    assert %{value: ^bytes} = Python.echo(c.context, [bytes], %{})
    assert %{status: :rejected} = Rust.increment(b.context, 9_223_372_036_854_775_808)
    assert %{value: 42} = Rust.increment(b.context, 41)
  end

  test "B3 scopes cannot move between callers or survive close", %{host: host} do
    client = connect(host, :python, "scoped")
    {:ok, scope} = Runtime.open_scope(client.context, "owner")
    {:ok, ctx} = Context.with_scope(client.context, scope)
    # Exercise explicit dynamic resources, independent of generated receiver admission.
    constructor = %{abi: 2, kind: :construct, module: "reference_guest", path: ["Counter"]}
    assert %{value: %Handle{} = handle} = Runtime.invoke(ctx, constructor, [4], %{})
    add = %{abi: 2, kind: :method, receiver: handle, path: ["add"]}
    other = Task.async(fn -> Runtime.invoke(ctx, add, [100], %{}) end)
    assert %{status: :rejected} = Task.await(other)
    assert %{status: :completed, value: 5} = Runtime.invoke(ctx, add, [1], %{})
    assert %{status: :completed, error: nil} = Runtime.close_scope(ctx)
    assert %{status: :rejected} = Runtime.invoke(ctx, add, [1], %{})
  end

  test "B3 unapproved operation contract cannot reach a guest", %{host: host} do
    client = connect(host, :python, "denied", admission_policy: nil)
    assert %{status: :rejected, error: %{code: :admission_denied}} =
             Python.echo(client.context, ["private-input"], %{})
  end

  test "B4 loss after the guest effect never replays or crosses instances", %{host: host, tmp_dir: dir} do
    marker = Path.join(dir, "effects")
    client = connect(host, :python, "doomed")
    other = connect(host, :python, "survivor")
    assert %{status: :unknown, trace: trace} = Python.crash(client.context, [marker], %{})
    assert %{status: :completed, value: 7} = Python.echo(other.context, [7], %{})
    fresh = connect(host, :python, "doomed")
    assert %{value: 8} = Python.echo(fresh.context, [8], %{})
    refute Python.echo(client.context, [9], %{}).status == :completed
    assert File.read!(marker) == trace.trace_id <> "\n"
  end
end
