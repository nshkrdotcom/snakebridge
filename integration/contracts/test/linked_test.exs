Code.require_file("../fixtures/barrier.exs", __DIR__)

defmodule LinkedTest do
  use ExUnit.Case, async: true
  @scope Sub.Channel.containment()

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
                   principal: FixtureInstallation.principal(),
                   profile: bad
                 )
      end

      {:ok, pid} =
        SnakeBridge.Direct.start_link(
          FixtureInstallation.options(custody: %{provider: Snakepit.Sub.Binding}, profile: p)
        )

      :ok = SnakeBridge.Direct.await_ready(pid, 10_000)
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
      {task, witness} = block(pid, @api, ctx)

      contenders = for _ <- 1..2, do: Task.async(fn -> @api.pressure_outcome(ctx, 0) end)

      for result <- Task.await_many(contenders),
          do: assert(%{status: :rejected, error: %{code: :busy}} = result)

      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      assert %{status: :unknown} = Task.await(task)
      :ok = ContractBarrier.exited!(witness)
    end

    @tag :slow
    test "#{lang} loss after an observed effect cannot replay or poison a sibling" do
      {pid, ctx} = Live.start(@lang, "lost")
      {other, sibling} = Live.start(@lang, "live")
      marker = Path.join(System.tmp_dir!(), "sb-" <> Base.encode16(:crypto.strong_rand_bytes(16)))
      File.write!(marker, "", [:exclusive])
      on_exit(fn -> File.rm!(marker) end)
      {task, witness} = block(pid, @api, ctx, marker, "kill")
      assert File.read!(marker) == "!"
      :ok = ContractBarrier.kill!(witness)
      :ok = ContractBarrier.exited!(witness)
      assert %{status: :unknown} = Task.await(task)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      assert File.read!(marker) == "!"
      assert %{status: :completed} = @api.pressure_outcome(sibling, 0)
      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(other)
      {replacement, fresh} = Live.start(@lang, "replacement")
      assert %{status: :completed} = @api.pressure_outcome(fresh, 0)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(replacement)
      assert File.read!(marker) == "!"
    end

    @tag :slow
    test "#{lang} expiry after receipt leaves no new dispatch" do
      {pid, ctx} = Live.start(@lang, "timeout")
      ref = Process.monitor(pid)
      {task, witness} = block(pid, @api, %{ctx | budget_ms: 500})
      assert %{status: :unknown} = Task.await(task)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000
      :ok = ContractBarrier.exited!(witness)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
    end

    @tag :slow
    test "#{lang} caller death cannot release a claimed lane" do
      {pid, ctx} = Live.start(@lang, "caller")
      {task, witness} = block(pid, @api, ctx)
      ref = Process.monitor(pid)
      Task.shutdown(task, :brutal_kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      :ok = ContractBarrier.exited!(witness)
    end

    @tag :slow
    test "#{lang} actual executor releases complete bounded handle batches atomically" do
      {pid, ctx} = Live.start(@lang, "batch-release")

      try do
        {:ok, scope} = SnakeBridge.Runtime.open_scope(ctx, "owner")
        scoped = %{ctx | scope: scope}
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
        end

        # No intervening mutation can repair a partially released batch.
        # Check the entire inventory and its capacity once after the refusals.
        for handle <- handles, do: assert({:ok, 1} = @api.size(scoped, handle))

        assert %{status: :rejected, error: %{code: :handle_capacity}} =
                 @api.retain_outcome(scoped, %Snakepit.Core.Value.Bytes{data: "a"})

        assert {:ok, _} = @api.pressure(scoped, 0)
        assert %{status: :completed, error: nil} = SnakeBridge.Runtime.release(scoped, first)
        assert %{status: :rejected} = @api.size_outcome(scoped, first)
        replacement = retain.()
        assert {:ok, 1} = @api.size(scoped, replacement)

        assert %{status: :rejected, error: %{code: :handle_capacity}} =
                 @api.retain_outcome(scoped, %Snakepit.Core.Value.Bytes{data: "a"})

        handles = [replacement | tl(handles)]
        assert %{status: :completed, error: nil, value: nil} = release.(handles)

        for handle <- handles,
            do: assert(%{status: :rejected} = @api.size_outcome(scoped, handle))

        replacement = retain.()
        assert {:ok, 1} = @api.size(scoped, replacement)
        assert %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(scoped)
        assert %{status: :rejected} = @api.size_outcome(scoped, replacement)
      after
        assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      end
    end

    for fault <- [:session, :endpoint, :guardian, :relay, :local_guardian] do
      @fault fault
      @tag if(fault in [:relay, :local_guardian], do: :local, else: :slow)
      test "#{lang} #{@fault} loss while a guest holds the lane" do
        {pid, ctx} =
          if @fault in [:relay, :local_guardian] do
            opts = [
              profile: Live.profile(@lang),
              custody: %{provider: Snakepit.Sub.Binding},
              channel: {:local, ContractPaths.relay()}
            ]

            {pid, ctx} = Live.ready(opts, 10_000)
            Live.check(@lang, ctx)
            # SP3 bootstrap is inherited launch data. The local application
            # carrier must be the actual ready owner; a historical stdout
            # prefix length is neither a bootstrap nor an acquisition proof.
            assert %{
                     state: %{available: %{stdout: 0}, output: "", local_phase: :ready},
                     carrier: {Snakepit.Carrier.LocalPort, %{port: carrier_port}}
                   } = :sys.get_state(pid)

            assert is_port(carrier_port)
            {pid, ctx}
          else
            Live.start(@lang, "failure")
          end

        Process.unlink(pid)
        ref = Process.monitor(pid)
        {task, witness} = block(pid, @api, ctx)
        session = original_session!(pid)

        case @fault do
          :endpoint ->
            Process.exit(pid, :kill)

          :session ->
            Process.exit(session, :kill)

          :relay ->
            %{carrier: {Snakepit.Carrier.LocalPort, %{port: port}}} = :sys.get_state(pid)
            kill_native_owner!(port)

          _ ->
            %{conn: %{port: port}} = :sys.get_state(session)
            assert is_port(port)
            kill_native_owner!(port)
        end

        assert %{status: :unknown} = Task.await(task, 10_000)
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000
        :ok = ContractBarrier.exited!(witness)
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

  defp original_session!(guest) do
    %{custody: %{original_handle: handle}} = :sys.get_state(guest)

    [{session, {^handle, _slots}}] =
      Registry.lookup(Sub.Runtime.Registry, Sub.Contract.Handle.key(handle))

    %{client: %{handle: ^handle}} = :sys.get_state(session)
    session
  end

  defp kill_native_owner!(port) do
    {:os_pid, os_pid} = Port.info(port, :os_pid)
    {:ok, helper} = Sub.Transport.artifact()
    original = ContractWitness.identity!(helper, os_pid)

    witness =
      ContractWitness.open(ContractPaths.startup_fixture(), ["kill", to_string(os_pid)], 64)

    try do
      "ready" = ContractWitness.line!(witness, 5_000)
      ^original = ContractWitness.identity!(helper, os_pid)
      :ok = ContractWitness.acknowledge!(witness)
      # The helper holds the original pidfd/Windows process handle and records
      # its actual wait result. A process name or disappeared numeric PID does
      # not establish either identity or physical retirement.
      :ok = ContractBarrier.exited!(witness)
    after
      ContractWitness.close(witness)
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
             Snakepit.Pool.open_scope(pool, "owner",
               trace: %Snakepit.Core.Trace{trace_id: "bad", span_id: "bad"}
             )

    assert_receive {:trace, ^pool, :receive, {:disposition, _, ^endpoint, :resolved}}, 2000
    assert %{active: 0, unresolved: 0} = Snakepit.Pool.status(pool)
    assert {:ok, 9} = RustExample.square(ctx, 3)
    {task, witness} = block(endpoint, RustExample, ctx)
    caller = task.pid
    :ok = :sys.suspend(endpoint)

    ticket =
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

        ticket
      after
        :sys.resume(endpoint)
      end

    assert_receive {:DOWN, ^done, :process, ^endpoint, _}, 10_000
    assert_receive {:trace, ^pool, :receive, {:disposition, ^ticket, ^endpoint, :retired}}, 2000
    assert_receive {:trace, ^pool, :receive, {:DOWN, _, :process, ^endpoint, _}}, 2000
    :erlang.trace(pool, false, [:receive])
    assert %{active: 0, excluded: 1, unresolved: 0} = Snakepit.Pool.status(pool)
    :ok = ContractBarrier.exited!(witness)
  end

  @tag :slow
  test "member death after dispatch does not establish retirement" do
    {endpoint, _} = Live.start("rust", "loss")
    Process.unlink(endpoint)
    {:ok, member} = SnakeBridge.Direct.member(endpoint)
    pool = start_supervised!({Snakepit.Pool, members: [member]})
    {:ok, target, executor, opts} = Snakepit.Pool.context(pool)
    {:ok, ctx} = SnakeBridge.context(target, executor: executor, executor_options: opts)
    {task, witness} = block(endpoint, RustExample, ctx)
    :erlang.trace(pool, true, [:receive])
    Process.exit(endpoint, :kill)
    assert %{status: :unknown} = Task.await(task)
    assert_receive {:trace, ^pool, :receive, {:DOWN, _, :process, ^endpoint, _}}, 2000
    :erlang.trace(pool, false, [:receive])
    assert %{active: 0, excluded: 1, unresolved: 1} = Snakepit.Pool.status(pool)
    :ok = ContractBarrier.exited!(witness)
  end

  defp block(pid, api, ctx, marker \\ "", mode \\ "watch") do
    ContractBarrier.start(pid, fn -> api.barrier_outcome(ctx, marker) end, mode)
  end
end
