defmodule Reference.WireTest do
  @moduledoc """
  Only the test peer changes wire behavior. The actual host binding and Sub
  session remain in use. See fixtures/wire.md for the guest build contract.
  """
  use ExUnit.Case, async: true
  alias Reference.Routes
  alias SnakeBridge.Lite
  @moduletag :managed
  @moduletag :tmp_dir
  @moduletag timeout: 60_000

  setup do
    %{host: start_supervised!({DynamicSupervisor, strategy: :one_for_one})}
  end

  defp probe(host, {language, _} = route, mode, dir, port \\ 0) do
    receipt = Path.join(dir, "#{mode}.observed")
    args = ["--contract-probe", mode, receipt, Integer.to_string(port)]
    argv = case language do
      :python -> ["-I", Path.expand("../stage/reference_peer.py", __DIR__) | args]
      :rust -> args
    end
    opts = Routes.options(route, mode) |> Keyword.put(:argv, argv)
    {Lite.connect(host, language, opts), receipt}
  end

  for {language, wire} = route <- Routes.all() do
    @route route
    test "B3 #{language}/#{wire} refuses a mismatched guest before readiness", ctx do
      for mode <- ["wrong-proof", "wrong-release"] do
        {{:error, reason}, receipt} = probe(ctx.host, @route, mode, ctx.tmp_dir)
        # Startup failure alone cannot pass this gate.
        assert File.read!(receipt) == mode
        refute inspect(reason) =~ "private-probe-canary"
      end
    end
  end

  # The framing and retention boundary is shared. Exercise its destructive
  # cases once per OS. Both language readers still run the live parity gate.
  @pipe {:rust, :stdio}
  test "P3 fragmented frames survive stderr pressure", ctx do
    {{:ok, client}, receipt} = probe(ctx.host, @pipe, "fragment", ctx.tmp_dir)
    assert %{status: :completed, value: "λ"} = Routes.call(@pipe, client, :echo, ["λ"])
    assert %{status: :completed, value: "next"} = Routes.call(@pipe, client, :echo, ["next"])
    assert File.read!(receipt) == "fragment"
  end

  test "P3 oversized and incomplete replies poison only their session", ctx do
    for mode <- ["oversize", "truncate"] do
      {{:ok, client}, receipt} = probe(ctx.host, @pipe, mode, ctx.tmp_dir)
      path = Path.join(ctx.tmp_dir, mode <> ".effects")
      assert %{status: :unknown} = Routes.call(@pipe, client, :record, [path, "!"])
      assert File.read!(receipt) == mode
      assert %{status: :rejected} = Routes.call(@pipe, client, :record, [path, "?"])
      assert File.read!(path) == "!"
    end
  end

  test "P3 a real retained-output gap invalidates the session", ctx do
    marker = Path.join(ctx.tmp_dir, "effect")
    parent = self()
    # Decorate the binding's input at the public Sub cursor boundary. Lose a
    # single response segment after dispatch and demand the original cursor.
    reader = fn handle, channel, cursor, opts ->
      result = Sub.read(handle, channel, cursor, opts)
      with :stdout <- channel,
           {:ok, %{data: <<_, _::binary>>, next_cursor: next}} <- result,
           true <- File.exists?(marker) do
        :ok = Sub.ack(handle, :stdout, next)
        {:ok, %{gap: {^cursor, ^next, _}}} = gap = Sub.read(handle, channel, cursor, opts)
        send(parent, :gap_observed)
        gap
      else
        _ -> result
      end
    end
    client = Routes.connect(ctx.host, @pipe, "gap", binding_options: [read: reader])
    assert %{status: :unknown} = Routes.call(@pipe, client, :record, [marker, "!"])
    assert_receive :gap_observed
    assert %{status: :rejected} = Routes.call(@pipe, client, :record, [marker, "?"])
    assert File.read!(marker) == "!"
  end

  test "P3 stop can revoke a session while a large write is stalled", ctx do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)
    {{:ok, client}, _} = probe(ctx.host, @pipe, "stall", ctx.tmp_dir, port)
    task = Task.async(fn -> Routes.call(@pipe, client, :echo, [String.duplicate("x", 524_288)]) end)
    {:ok, control} = :gen_tcp.accept(listener, 10_000)
    assert {:ok, "!"} = :gen_tcp.recv(control, 1, 5_000)
    assert :ok = Task.await(Task.async(fn -> Lite.stop(client) end), 5_000)
    assert %{status: :unknown} = Task.await(task, 5_000)
    assert {:error, :closed} = :gen_tcp.recv(control, 1, 5_000)
    :gen_tcp.close(control)
    :gen_tcp.close(listener)
  end
end
