defmodule LinkedTest do
  use ExUnit.Case, async: true
  @moduletag :slow
  @scope SubCore.Channel.containment()

  for {lang, api} <- [{"python", PyExample}, {"rust", RustExample}] do
    @lang lang
    @api api
    test "#{lang} approved deployment, real calls, scoped objects and pressure" do
      p = Live.profile(@lang)

      for bad <- [%{p | digest: "changed"}, %{p | artifact: "changed"}, Map.put(p, :argv, [])] do
        assert {:error, %{code: :invalid_deployment}} =
                 SnakeBridge.Direct.start_link(custody: %{provider: Snakepit.Sub.Binding}, profile: bad)
      end

      {:ok, pid} = SnakeBridge.Direct.start_link(custody: %{provider: Snakepit.Sub.Binding}, profile: p)
      :ok = SnakeBridge.Direct.await_ready(pid, 10000)
      {:ok, ctx} = SnakeBridge.Direct.context(pid)
      Live.check(@lang, ctx)
      Live.resources(@lang, ctx)
      %{value: guest} = @api.pressure_outcome(ctx, 0)
      assert %{value: ^guest} = @api.pressure_outcome(ctx, 2_097_152)
      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
    end

    test "#{lang} one claimed lane rejects contenders and preserves stop capacity" do
      {pid, ctx} = Live.start(@lang, "busy")
      {task, peer} = block(@api, ctx)

      for _ <- 1..128,
          do: assert(%{status: :rejected, error: %{code: :busy}} = @api.pressure_outcome(ctx, 0))

      assert {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
      assert %{status: :unknown} = Task.await(task)
      :gen_tcp.close(peer)
    end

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

    test "#{lang} expiry after receipt leaves no new dispatch" do
      {pid, ctx} = Live.start(@lang, "timeout")
      ref = Process.monitor(pid)
      {task, peer} = block(@api, %{ctx | budget_ms: 500})
      assert %{status: :unknown} = Task.await(task)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10000
      assert {:error, :closed} = :gen_tcp.recv(peer, 1, 5000)
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
    end

    test "#{lang} caller death cannot release a claimed lane" do
      {pid, ctx} = Live.start(@lang, "caller")
      {task, peer} = block(@api, ctx)
      ref = Process.monitor(pid)
      Task.shutdown(task, :brutal_kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10000
      assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      assert {:error, :closed} = :gen_tcp.recv(peer, 1, 5000)
    end

    for fault <- [:session, :endpoint, :guardian] do
      @fault fault
      test "#{lang} #{@fault} loss while a guest holds the lane" do
        {pid, ctx} = Live.start(@lang, "failure")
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

          :guardian ->
            {:links, links} = Process.info(session, :links)
            [port] = Enum.filter(links, &is_port/1)
            {:os_pid, os} = Port.info(port, :os_pid)

            if @scope == :strong do
              cmd =
                "$p = Get-Process -Id #{os} -ErrorAction Stop; if ($p.ProcessName -notlike 'subd-*') { exit 1 }; $p.Kill()"

              {_, 0} =
                System.cmd("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", cmd])
            else
              assert Path.basename(File.read_link!("/proc/#{os}/exe")) =~ "subd-"
              {_, 0} = System.cmd("/bin/kill", ["-KILL", Integer.to_string(os)])
            end
        end

        assert %{status: :unknown} = Task.await(task, 10000)
        assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10000
        :gen_tcp.close(peer)
        assert %{status: :rejected} = @api.pressure_outcome(ctx, 0)
      end
    end
  end

  test "a dead pooled caller cannot free a dispatched member before disposition" do
    {endpoint, pinned} = Live.start("rust", "lease")
    done = Process.monitor(endpoint)
    {:ok, member} = SnakeBridge.Direct.member(endpoint)
    pool = start_supervised!({Snakepit.Pool, members: [member]})
    {:ok, target, executor, opts} = Snakepit.Pool.context(pool)
    {:ok, ctx} = SnakeBridge.context(target, executor: executor, executor_options: opts)
    assert {:ok, 9} = RustExample.square(ctx, 3)
    {task, peer} = block(RustExample, ctx)
    caller = task.pid
    :ok = :sys.suspend(endpoint)
    try do
      assert %{active: 1} = Snakepit.Pool.status(pool)
      assert %{status: :rejected, error: %{code: :busy}} = RustExample.square_outcome(pinned, 3)
      :erlang.trace(pool, true, [:receive])
      Task.shutdown(task, :brutal_kill)
      assert_receive {:trace, ^pool, :receive, {:DOWN, _, :process, ^caller, _}}, 2000
      assert %{active: 1} = Snakepit.Pool.status(pool)
    after
      :sys.resume(endpoint)
      :gen_tcp.close(peer)
    end
    assert_receive {:DOWN, ^done, :process, ^endpoint, _}, 10_000
    assert_receive {:trace, ^pool, :receive, {:DOWN, _, :process, ^endpoint, _}}, 2000
    assert %{active: 0, excluded: 1} = Snakepit.Pool.status(pool)
  end

  test "a full handle table permits reads and copied results" do
    {pid, ctx} = Live.start("rust", "capacity")
    try do
      {:ok, scope} = SnakeBridge.Runtime.open_scope(ctx, "owner")
      scoped = %{ctx | scope: scope}
      retain = fn -> RustExample.retain_outcome(%{scoped | result_policy: :ref}, %Snakepit.Core.Value.Bytes{data: "a"}) end
      handles = for _ <- 1..32, do: retain.().value
      assert %{status: :rejected, error: %{code: :handle_capacity}} = retain.()
      assert {:ok, 1} = RustExample.size(scoped, hd(handles))
      assert {:ok, 9} = RustExample.square(scoped, 3)
      assert %{status: :completed} = SnakeBridge.Runtime.close_scope(scoped)
    after
      {:ok, _} = SnakeBridge.Direct.stop(pid)
    end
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
