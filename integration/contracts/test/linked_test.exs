defmodule LinkedTest do
  use ExUnit.Case, async: true
  @scope SubCore.Channel.containment()

  for {lang, api} <- [{"python", PyExample}, {"rust", RustExample}] do
    @lang lang
    @api api
    @tag :slow
    test "#{lang} approved deployment, real calls, scoped objects and pressure" do
      p = Live.profile(@lang)

      for bad <- [
            %{p | digest: "changed"},
            %{p | manifest_sha256: "changed"},
            Map.put(p, :argv, [])
          ] do
        assert {:error, %{code: :invalid_profile}} =
                 SnakeBridge.Direct.start_link(
                   custody: %{provider: Snakepit.Sub.Binding},
                   profile: bad
                 )
      end

      {:ok, pid} =
        SnakeBridge.Direct.start_link(custody: %{provider: Snakepit.Sub.Binding}, profile: p)

      :ok = SnakeBridge.Direct.await_ready(pid, 10000)
      {:ok, ctx} = SnakeBridge.Direct.context(pid)
      Live.check(@lang, ctx)
      Live.resources(@lang, ctx)
      %{value: guest} = @api.pressure_outcome(ctx, 0)
      assert %{value: ^guest} = @api.pressure_outcome(ctx, 2_097_152)
      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
    end

    @tag :slow
    test "#{lang} invalid converted result retains execution and caller correlation" do
      {pid, ctx} = Live.start(@lang, "invalid-result")
      Process.unlink(pid)
      monitor = Process.monitor(pid)
      receipt = @api.nonfinite_outcome(ctx, 0)

      assert %{
               status: :completed,
               result_validity: :invalid,
               resource_safety: :quarantine,
               value: nil,
               error: %{code: :invalid_foreign_result}
             } = receipt

      assert {:error,
              %SnakeBridge.Error{
                status: :completed,
                kind: :invalid_result,
                request_id: request,
                attempt_id: attempt
              }} = SnakeBridge.Result.project(receipt)

      assert request == receipt.request_id and attempt == receipt.attempt_id
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 10_000
    end

    @tag :slow
    test "#{lang} one claimed lane rejects contenders and preserves stop capacity" do
      {pid, ctx} = Live.start(@lang, "busy")
      {task, peer} = block(@api, ctx)

      for _ <- 1..128,
          do: assert(%{status: :rejected, error: %{code: :busy}} = @api.pressure_outcome(ctx, 0))

      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      assert %{status: :unknown} = Task.await(task)
      :gen_tcp.close(peer)
    end

    @tag :slow
    test "#{lang} loss after an observed effect cannot replay or poison a sibling" do
      {_, ctx} = Live.start(@lang, "lost")
      {other, sibling} = Live.start(@lang, "live")
      {task, peer} = block(@api, ctx)
      :ok = :gen_tcp.send(peer, "x")
      assert {:error, :closed} = :gen_tcp.recv(peer, 1, 5000)
      assert %{status: :unknown} = Task.await(task)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      assert %{status: :completed} = @api.pressure_outcome(sibling, 0)
      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(other)
    end

    @tag :slow
    test "#{lang} expiry after receipt leaves no new dispatch" do
      {pid, ctx} = Live.start(@lang, "timeout")
      ref = Process.monitor(pid)
      {task, peer} = block(@api, %{ctx | budget_ms: 500})
      assert %{status: :unknown} = Task.await(task)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10000
      assert {:error, :closed} = :gen_tcp.recv(peer, 1, 5000)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
    end

    @tag :slow
    test "#{lang} caller death cannot release a claimed lane" do
      {pid, ctx} = Live.start(@lang, "caller")
      {task, peer} = block(@api, ctx)
      ref = Process.monitor(pid)
      Task.shutdown(task, :brutal_kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10000
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      assert {:error, :closed} = :gen_tcp.recv(peer, 1, 5000)
    end

    @tag :slow
    test "#{lang} actual executor releases complete bounded handle batches atomically" do
      {pid, ctx} = Live.start(@lang, "batch-release")

      try do
        {:ok, scope} = SnakeBridge.Runtime.open_scope(ctx, "owner")
        scoped = %{ctx | scope: scope, result_policy: :ref}
        executor = ctx.executor

        release = fn handles ->
          executor.release(ctx.target, scope, handles, ctx.executor_options)
        end

        retain = fn ->
          assert %{status: :completed, error: nil, value: %Snakepit.Core.Handle{} = handle} =
                   @api.retain_outcome(scoped, %Snakepit.Core.Value.Bytes{data: "a"})

          handle
        end

        assert %{status: :completed, error: nil, value: nil} = release.([])
        pair = for _ <- 1..2, do: retain.()
        for handle <- pair, do: assert({:ok, 1} = @api.size(scoped, handle))
        assert %{status: :completed, error: nil, value: nil} = release.(pair)
        for handle <- pair, do: assert(%{status: :rejected} = @api.size_outcome(scoped, handle))

        handles = for _ <- 1..32, do: retain.()

        assert %{status: :rejected, error: %{code: :handle_capacity}} =
                 @api.retain_outcome(scoped, %Snakepit.Core.Value.Bytes{data: "a"})

        assert %{status: :completed, error: nil, value: nil} = release.([])
        last = List.last(handles)
        first = hd(handles)
        invalid_last = List.replace_at(handles, -1, %{last | id: "missing"})
        mixed_fence = List.replace_at(handles, -1, %{last | owner_id: "intruder"})

        for invalid <- [[first, first], invalid_last, mixed_fence] do
          assert %{status: :rejected} = release.(invalid)
          # Every original resource remains physically readable after refusal.
          for handle <- handles, do: assert({:ok, 1} = @api.size(scoped, handle))

          assert %{status: :rejected, error: %{code: :handle_capacity}} =
                   @api.retain_outcome(scoped, %Snakepit.Core.Value.Bytes{data: "a"})
        end

        assert %{status: :completed, error: nil, value: nil} = release.(handles)

        for handle <- handles,
            do: assert(%{status: :rejected} = @api.size_outcome(scoped, handle))

        replacement = retain.()
        assert {:ok, 1} = @api.size(scoped, replacement)
        assert %{status: :completed, error: nil, value: nil} = release.([replacement])
        assert %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(scoped)
      after
        assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      end
    end

    @tag :slow
    test "#{lang} full handle table permits reads, copies and reuse after release" do
      {pid, ctx} = Live.start(@lang, "capacity")

      try do
        {:ok, scope} = SnakeBridge.Runtime.open_scope(ctx, "owner")
        scoped = %{ctx | scope: scope}

        retain = fn ->
          @api.retain_outcome(%{scoped | result_policy: :ref}, %Snakepit.Core.Value.Bytes{
            data: "a"
          })
        end

        handles = for _ <- 1..32, do: retain.().value
        assert %{status: :rejected, error: %{code: :handle_capacity}} = retain.()
        assert {:ok, 1} = @api.size(scoped, hd(handles))
        assert {:ok, _} = @api.pressure(scoped, 0)

        assert %{status: :completed, error: nil} =
                 SnakeBridge.Runtime.release(scoped, hd(handles))

        assert %{status: :completed, value: %Snakepit.Core.Handle{}} = retain.()
        assert %{status: :rejected, error: %{code: :handle_capacity}} = retain.()
        assert %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(scoped)
      after
        assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      end
    end

    for fault <- [:session, :endpoint, :guardian, :relay, :local_guardian] do
      @fault fault
      @tag if fault in [:relay, :local_guardian], do: :local, else: :slow
      test "#{lang} #{@fault} loss while a guest holds the lane" do
        {pid, ctx} =
          if @fault in [:relay, :local_guardian] do
            opts = [
              profile: Live.profile(@lang),
              custody: %{provider: Snakepit.Sub.Binding},
              channel: {:local, ContractPaths.relay()}
            ]

            {pid, ctx} = Live.ready(opts, 10000)
            Live.check(@lang, ctx)
            assert %{state: %{available: %{stdout: 0}, offset: 84}} = :sys.get_state(pid)
            {pid, ctx}
          else
            Live.start(@lang, "failure")
          end

        Process.unlink(pid)
        ref = Process.monitor(pid)
        {task, peer} = block(@api, ctx)
        {:monitors, monitors} = Process.info(pid, :monitors)
        [{:process, session}] = List.delete(monitors, {:process, task.pid})

        case @fault do
          :endpoint ->
            Process.exit(pid, :kill)

          :session ->
            Process.exit(session, :kill)

          :relay ->
            %{local: {port, :ready}} = :sys.get_state(pid)
            kill_port(port, "snakepit-local")

          _ ->
            {:links, links} = Process.info(session, :links)
            [port] = Enum.filter(links, &is_port/1)
            kill_port(port, "subd-")
        end

        assert %{status: :unknown} = Task.await(task, 10000)
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10000
        assert {:error, reason} = :gen_tcp.recv(peer, 1, 5000)
        assert reason in [:closed, :econnreset]
        :gen_tcp.close(peer)
        assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      end
    end
  end

  @tag :slow
  test "Python wrong copied and retained values never become published handles" do
    for operation <- [:wrong_type_outcome, :invalid_retained_outcome] do
      {pid, ctx} = Live.start("python", "invalid-conversion")
      Process.unlink(pid)
      monitor = Process.monitor(pid)

      {context, input} =
        if operation == :invalid_retained_outcome do
          {:ok, scope} = SnakeBridge.Runtime.open_scope(ctx, "owner")
          {%{ctx | scope: scope}, %Snakepit.Core.Value.Bytes{data: "source"}}
        else
          {ctx, 0}
        end

      receipt = apply(PyExample, operation, [context, input])

      assert %{
               status: :completed,
               result_validity: :invalid,
               resource_safety: :quarantine,
               value: nil,
               error: %{code: :invalid_foreign_result}
             } = receipt

      assert {:error,
              %SnakeBridge.Error{kind: :invalid_result, request_id: request, attempt_id: attempt}} =
               SnakeBridge.Result.project(receipt)

      assert request == receipt.request_id and attempt == receipt.attempt_id
      assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 10_000
    end
  end

  defp kill_port(port, prefix) do
    {:os_pid, os} = Port.info(port, :os_pid)

    if @scope == :strong do
      cmd =
        "$p = Get-Process -Id #{os} -ErrorAction Stop; if ($p.ProcessName -notlike '#{prefix}*') { exit 1 }; $p.Kill()"

      {_, 0} = System.cmd("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", cmd])
    else
      assert String.starts_with?(Path.basename(File.read_link!("/proc/#{os}/exe")), prefix)
      {_, 0} = System.cmd("/bin/kill", ["-KILL", Integer.to_string(os)])
    end
  end

  @tag :slow
  test "a dead pooled caller cannot free a dispatched member before disposition" do
    {endpoint, pinned} = Live.start("rust", "lease")
    done = Process.monitor(endpoint)
    {:ok, member} = SnakeBridge.Direct.member(endpoint)
    pool = start_supervised!({Snakepit.Pool, members: [member], max_queue: 0})
    {:ok, target, executor, opts} = Snakepit.Pool.context(pool)
    {:ok, ctx} = SnakeBridge.context(target, executor: executor, executor_options: opts)
    :erlang.trace(pool, true, [:receive])

    assert {:error, %{code: :invalid_correlation}} =
             Snakepit.Pool.open_scope(pool, "owner", request_id: "call")

    assert_receive {:trace, ^pool, :receive, {:disposition, _, ^endpoint, :resolved}}, 2000
    assert %{active: 0, unresolved: 0} = Snakepit.Pool.status(pool)
    assert {:ok, 9} = RustExample.square(ctx, 3)
    {task, peer} = block(RustExample, ctx)
    caller = task.pid
    :ok = :sys.suspend(endpoint)

    try do
      assert %{active: 1} = Snakepit.Pool.status(pool)
      assert %{status: :rejected, error: %{code: :busy}} = RustExample.square_outcome(pinned, 3)
      Task.shutdown(task, :brutal_kill)
      assert_receive {:trace, ^pool, :receive, {:DOWN, _, :process, ^caller, _}}, 2000
      assert %{active: 1} = Snakepit.Pool.status(pool)
      [ticket] = Map.keys(:sys.get_state(pool).jobs)
      send(pool, {:unresponsive, ticket, endpoint})
      assert %{active: 0, excluded: 1, unresolved: 1} = Snakepit.Pool.status(pool)

      assert %{status: :rejected, error: %{code: :queue_full}} =
               RustExample.square_outcome(ctx, 3)
    after
      :sys.resume(endpoint)
      :gen_tcp.close(peer)
    end

    assert_receive {:DOWN, ^done, :process, ^endpoint, _}, 10_000
    assert_receive {:trace, ^pool, :receive, {:DOWN, _, :process, ^endpoint, _}}, 2000
    :erlang.trace(pool, false, [:receive])
    assert %{active: 0, excluded: 1, unresolved: 1} = Snakepit.Pool.status(pool)
  end

  @tag :slow
  test "member death after dispatch does not establish retirement" do
    {endpoint, _} = Live.start("rust", "loss")
    Process.unlink(endpoint)
    {:ok, member} = SnakeBridge.Direct.member(endpoint)
    pool = start_supervised!({Snakepit.Pool, members: [member]})
    {:ok, target, executor, opts} = Snakepit.Pool.context(pool)
    {:ok, ctx} = SnakeBridge.context(target, executor: executor, executor_options: opts)
    {task, peer} = block(RustExample, ctx)
    :erlang.trace(pool, true, [:receive])
    Process.exit(endpoint, :kill)
    assert %{status: :unknown} = Task.await(task)
    assert_receive {:trace, ^pool, :receive, {:DOWN, _, :process, ^endpoint, _}}, 2000
    :erlang.trace(pool, false, [:receive])
    assert %{active: 0, excluded: 1, unresolved: 1} = Snakepit.Pool.status(pool)
    :gen_tcp.close(peer)
  end

  defp block(api, ctx) do
    {:ok, l} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(l)
    task = Task.async(fn -> api.barrier_outcome(ctx, port) end)
    {:ok, peer} = :gen_tcp.accept(l, 5000)
    :gen_tcp.close(l)
    assert {:ok, "!"} = :gen_tcp.recv(peer, 1, 5000)
    {task, peer}
  end
end
