defmodule Reference.ManagedTest do
  use ExUnit.Case, async: true
  use ExUnitProperties
  alias SnakeBridge.{Lite, Runtime, Context}
  alias Snakepit.Core.{Handle, Value.Bytes}
  alias Reference.{Python, Rust, Routes}
  import Reference.Routes, only: [connect: 3, connect: 4, call: 4]

  @moduletag timeout: 120_000
  @moduletag :managed
  @moduletag :tmp_dir

  setup do
    %{host: start_supervised!({DynamicSupervisor, strategy: :one_for_one})}
  end

  property "P1/B2 four independent workers execute the same bounded histories", %{host: host, tmp_dir: dir} do
    clients = for {language, transport} = route <- Routes.all() do
      id = "#{language}-#{transport}"
      client = connect(host, route, id)
      expected = Atom.to_string(transport)
      assert %{value: ^expected} = call(route, client, :channel, [])
      {route, client, Path.join(dir, id)}
    end

    # Keep four real processes warm. Reset the external oracle for each shrink.
    check all tokens <- list_of(string(:utf8, max_length: 20), min_length: 1, max_length: 4),
              max_runs: 100 do
      tasks = for {route, client, journal} <- clients do
        Task.async(fn ->
          File.write!(journal, "")
          replies = for token <- tokens do
            bytes = token <> "!"
            reply = call(route, client, :record, [journal, bytes])
            assert %{status: :completed, error: nil, value: ^bytes} = reply
            assert reply.trace.trace_id =~ ~r/^[0-9a-f]{32}$/
            assert reply.trace.span_id =~ ~r/^[0-9a-f]{16}$/
            reply
          end
          assert File.read!(journal) == Enum.map_join(tokens, &(&1 <> "!"))
          assert [_] = Enum.uniq_by(replies, & &1.worker.incarnation_id)
          replies
        end)
      end
      histories = Task.await_many(tasks, 30_000)
      assert length(Enum.uniq_by(histories, &hd(&1).worker.incarnation_id)) == 4
      replies = List.flatten(histories)
      for key <- [& &1.request_id, & &1.attempt_id, & &1.trace.trace_id] do
        assert length(Enum.uniq_by(replies, key)) == length(replies)
      end
    end
  end

  for {language, transport} = route <- Routes.all() do
    @route route
    test "P2/P3/B3/B4 #{language}/#{transport} contention, admission and lost settlement",
         %{host: host, tmp_dir: dir} do
      a = connect(host, @route, "a")
      b = connect(host, @route, "b")
      marker = Path.join(dir, "effects")
      {lang, _} = @route
      opts = Routes.options(@route, "missing") |> Keyword.delete(:admission_policy)
      assert {:ok, local} = Lite.connect(host, lang, opts)
      assert %{status: :completed, value: "approved"} = call(@route, local, :echo, ["approved"])
      assert :ok = Lite.stop(local)
      delegated = Keyword.put(opts, :principal_resolver, fn _ -> :denied end)
      assert {:error, %{code: :admission_denied}} = Lite.connect(host, lang, delegated)
      denied = connect(host, @route, "denied", admission_policy: fn _, _, _ -> :deny end)
      assert %{status: :rejected, error: %{code: :admission_denied} = error} =
        call(@route, denied, :record, [marker, "private-input"])
      refute inspect(error) =~ "private-input"
      assert :ok = Lite.stop(denied)
      assert %{status: :rejected} = call(@route, a, :record, [marker, String.duplicate("x", 1_048_577)])
      refute File.exists?(marker)

      {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
      {:ok, port} = :inet.port(listener)
      pending = Task.async(fn -> call(@route, a, :park, [port]) end)
      {:ok, barrier} = :gen_tcp.accept(listener, 10_000)
      assert {:ok, "!"} = :gen_tcp.recv(barrier, 1, 5_000)
      assert %{status: :rejected, error: %{code: :busy}} = call(@route, a, :record, [marker, "busy"])
      assert %{status: :completed, value: "live"} = call(@route, b, :echo, ["live"])
      :ok = :gen_tcp.send(barrier, "+")
      assert %{status: :completed, value: true, worker: old} = Task.await(pending)
      :gen_tcp.close(barrier)

      assert %{status: :unknown} = call(@route, a, :crash, [marker])
      fresh = connect(host, @route, "a")
      assert %{status: :rejected} = call(@route, a, :record, [marker, "late"])
      assert %{status: :completed, value: "new", worker: next} = call(@route, fresh, :echo, ["new"])
      refute old.incarnation_id == next.incarnation_id
      assert :ok = Lite.stop(fresh)
      assert %{status: :completed, value: "safe"} = call(@route, b, :echo, ["safe"])
      # The guest confirms entry first. The caller deadline expires while
      # the reply is withheld, independent of scheduler timing.
      timed = %{b | context: %{b.context | budget_ms: 2_000}}
      wait = Task.async(fn -> call(@route, timed, :park, [port]) end)
      {:ok, held} = :gen_tcp.accept(listener, 5_000)
      assert {:ok, "!"} = :gen_tcp.recv(held, 1, 5_000)
      assert %{status: :unknown} = Task.await(wait, 5_000)
      :gen_tcp.close(held)
      :gen_tcp.close(listener)
      assert %{status: :rejected} = call(@route, b, :record, [marker, "expired"])
      assert File.read!(marker) == "!"
    end
  end

  for transport <- [:socket, :stdio] do
    @transport transport
    test "B2 Rust #{transport} owned data and typed failures", %{host: host} do
      ctx = connect(host, {:rust, @transport}, "typed").context
      assert %{status: :rejected} = Rust.increment(ctx, 9_223_372_036_854_775_808)
      assert %{value: 42} = Rust.increment(ctx, 41)
      assert %{status: :completed, error: nil,
        value: %{"bytes" => %Bytes{data: <<255, 0>>}, "offsets" => [0, 1], "first_zero" => 1}} =
        Reference.Hex.decode(ctx, "ff00")
      assert %{value: %{"first_zero" => nil}} = Reference.Hex.decode(ctx, "01")
      assert %{status: :completed, error: %{}} = Reference.Hex.decode(ctx, "zz")
    end
  end

  for transport <- [:grpc, :stdio] do
    @transport transport
    test "B2 Python #{transport} argument presence, nested data and native errors", %{host: host} do
      ctx = connect(host, {:python, @transport}, "module").context
      assert %{value: "omitted"} = Python.describe(ctx, [], %{})
      assert %{value: "none"} = Python.describe(ctx, [], %{"value" => nil})
      value = [[%Bytes{data: <<0, 255>>}], "λ", -9_223_372_036_854_775_808]
      assert %{value: ^value} = Python.echo(ctx, [value], %{})
      assert %{status: :completed, error: %{}} = Python.encode_int(ctx, ["wrong"], %{})
      assert %{value: %Bytes{data: <<8, 42>>}} = Python.encode_int(ctx, [42], %{})
    end
  end

  test "B4 stateless continuity resolves only fresh attempts", %{host: host, tmp_dir: dir} do
    route = {:rust, :socket}
    client = connect(host, route, "stable", continuity: :stateless)
    marker = Path.join(dir, "once")
    assert %{status: :completed, worker: old} = call(route, client, :echo, ["before"])
    assert %{status: :unknown} = call(route, client, :crash, [marker])
    assert :ok = Lite.await_ready(client, 10_000)
    assert %{status: :completed, worker: new, value: "fresh"} = call(route, client, :echo, ["fresh"])
    refute old.incarnation_id == new.incarnation_id
    assert File.read!(marker) == "!"
    assert :ok = Lite.stop(client)
  end

  test "B3 copied-only Python refuses scopes before doing work", %{host: host} do
    ctx = connect(host, {:python, :stdio}, "copy").context
    assert {:error, %{code: :unsupported_capability}} = Runtime.open_scope(ctx, "owner")
    raw = %{abi: 2, kind: :call, module: "reference_guest", path: ["echo"]}
    assert %{status: :rejected} = Runtime.invoke(ctx, raw, ["private"], %{})
    assert %{value: "ok"} = Python.echo(ctx, ["ok"], %{})
  end

  test "B3 Python gRPC resources belong to one owner and expire on release", %{host: host} do
    actor = start_supervised!({Agent, fn -> "alice" end})
    resolve = fn _owner ->
      {:ok, %Snakepit.Core.Principal{kind: :authenticated, subject: Agent.get(actor, & &1)}}
    end
    client = connect(host, {:python, :grpc}, "scoped", admission_mode: :trusted_dynamic,
      principal_resolver: resolve, catalog: nil, export_table: nil)
    {:ok, scope} = Runtime.open_scope(client.context, "owner")
    {:ok, ctx} = Context.with_scope(client.context, scope)
    constructor = %{abi: 2, kind: :construct, module: "reference_guest", path: ["Counter"]}
    assert %{value: %Handle{} = handle} = Runtime.invoke(ctx, constructor, [4], %{})
    add = %{abi: 2, kind: :method, receiver: handle, path: ["add"]}
    # Same live owner, different attested subject. No user effect may occur.
    Agent.update(actor, fn _ -> "bob" end)
    assert %{status: :rejected} = Runtime.invoke(ctx, add, [100], %{})
    Agent.update(actor, fn _ -> "alice" end)
    other = Task.async(fn -> Runtime.invoke(ctx, add, [100], %{}) end)
    assert %{status: :rejected} = Task.await(other)
    assert %{status: :completed, value: 5} = Runtime.invoke(ctx, add, [1], %{})

    {:ok, refs} = Context.with_result_policy(ctx, :ref)
    echo = %{abi: 2, kind: :call, module: "reference_guest", path: ["echo"]}
    assert %{value: %Handle{} = ref} = Runtime.invoke(refs, echo, [[1, 2]], %{})
    assert %{value: [1, 2]} = Runtime.materialize(ctx, ref)
    assert %{status: :completed, error: nil} = Runtime.release(ctx, ref)
    assert %{error: %{}} = Runtime.materialize(ctx, ref)

    assert %{value: %Handle{kind: "iterator"} = cursor} =
      Runtime.invoke(ctx, %{echo | path: ["numbers"]}, [], %{})
    assert %{value: %{"state" => "item", "value" => 7}} = Runtime.next(ctx, cursor)
    assert %{status: :completed, error: nil} = Runtime.close_cursor(ctx, cursor)
    assert %{error: %{}} = Runtime.next(ctx, cursor)
    assert %{status: :completed, error: nil} = Runtime.close_scope(ctx)
    assert %{status: :rejected} = Runtime.invoke(ctx, add, [1], %{})
  end
end
