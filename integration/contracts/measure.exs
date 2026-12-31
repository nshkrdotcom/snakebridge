Code.require_file("fixtures/live.exs", __DIR__)
Code.require_file("fixtures/barrier.exs", __DIR__)
Code.require_file("../../tools/snakebridge_observer/lib/snake_bridge/command_lane.ex", __DIR__)
Code.require_file("../../tools/snakebridge_observer/lib/snake_bridge/command_owner.ex", __DIR__)
Code.require_file("../../tools/snakebridge_observer/lib/snake_bridge/command.ex", __DIR__)

defmodule Measure do
  alias Snakepit.Core.Settlement
  alias Snakepit.Core.Value.Bytes
  @scope Sub.Channel.containment()
  def log(row), do: IO.puts(JSON.encode!(row))

  def host(label) do
    :erlang.garbage_collect()

    log(%{
      stage: label,
      processes: length(Process.list()),
      ports: length(Port.list()),
      memory: :erlang.memory(:total),
      binaries: :erlang.memory(:binary),
      apps: Enum.sort(for {a, _, _} <- Application.started_applications(), do: Atom.to_string(a))
    })
  end

  def facts({pid, ctx}, lang) do
    %{custody: %{original_handle: handle}} = :sys.get_state(pid)
    [{session, {^handle, _slots}}] = Registry.lookup(Sub.Runtime.Registry, Sub.Contract.Handle.key(handle))
    %{client: %{handle: ^handle}, conn: %{port: port} = connection} = :sys.get_state(session)
    true = is_port(port) and Map.get(connection, :adapter) != :tls
    {:os_pid, guardian} = Port.info(port, :os_pid)

    api = if lang == "rust", do: RustExample, else: PyExample
    %{value: guest} = api.pressure_outcome(ctx, 0)

    {pid, session, port, guardian, guest}
  end

  def info(pid) do
    for key <- [:message_queue_len, :memory, :reductions, :monitors], into: %{} do
      {^key, v} = Process.info(pid, key)
      {key, if(is_list(v), do: length(v), else: v)}
    end
  end

  if @scope == :strong do
    defp windows_values(command) do
      result =
        SnakeBridge.Observer.Command.capture!("powershell.exe", [
          "-NoProfile",
          "-NonInteractive",
          "-Command",
          "$ErrorActionPreference='Stop'; " <> command
        ], timeout: 10_000, max_output: 65_536).output

      String.split(result) |> Enum.map(&String.to_integer/1)
    end

    def parent(pid) do
      [id] =
        windows_values(
          "(Get-CimInstance Win32_Process -Filter 'ProcessId=#{pid}').ParentProcessId"
        )

      id
    end

    def os(pid) do
      [threads, bytes, handles] =
        windows_values(
          "$p=Get-Process -Id #{pid}; $p.Threads.Count; $p.WorkingSet64; $p.HandleCount"
        )

      %{threads: threads, working_set: bytes, handles: handles}
    end

    def cpu(ids) do
      windows_values(
        "foreach ($i in @(#{Enum.join(ids, ",")})) { (Get-Process -Id $i).TotalProcessorTime.Ticks }"
      )
    end
  else
    def parent(pid) do
      [_, id | _] =
        File.read!("/proc/#{pid}/stat")
        |> String.split(") ", parts: 2)
        |> List.last()
        |> String.split()

      String.to_integer(id)
    end

    def os(pid) do
      fields = File.read!("/proc/#{pid}/status") |> String.split("\n")

      for name <- ["Threads", "VmRSS"],
          into: %{fds: length(Path.wildcard("/proc/#{pid}/fd/*"))} do
        line = Enum.find(fields, &String.starts_with?(&1, name <> ":"))
        {name, line |> String.split() |> Enum.at(1) |> String.to_integer()}
      end
    end

    def cpu(ids) do
      Enum.map(ids, fn pid ->
        [_, fields] = String.split(File.read!("/proc/#{pid}/stat"), ") ", parts: 2)

        fields
        |> String.split()
        |> Enum.slice(11, 2)
        |> Enum.map(&String.to_integer/1)
        |> Enum.sum()
      end)
    end
  end

  def port_bytes(port) do
    for k <- [:input, :output], do: elem(Port.info(port, k), 1)
  end

  def inventory(lang, n) do
    boot = MapSet.new(Process.list())
    {us, clients} = :timer.tc(fn -> for i <- 1..n, do: Live.start(lang, "client-#{i}") end)
    hosts = Enum.map(clients, &facts(&1, lang))
    live = MapSet.new(for {pid, sub, _, _, _} <- hosts, p <- [pid, sub], do: p)
    true = MapSet.difference(MapSet.new(Process.list()), boot) == live
    ids = Enum.flat_map(hosts, fn {_, _, _, g, c} -> [g, c] end)
    initial = cpu(ids)
    log(%{language: lang, count: n, cold_us: us})
    host("#{lang}-#{n}")
    before = for {_, _, port, _, _} <- hosts, do: port_bytes(port)
    true = length(Enum.uniq_by(hosts, &elem(&1, 4))) == n
    # Fixed observation window, never used to establish readiness.
    receive do
    after
      1000 -> :ok
    end

    log(%{language: lang, idle_cpu_ticks: Enum.zip_with(cpu(ids), initial, &-/2)})

    for {{pid, session, port, g, c}, bytes} <- Enum.zip(hosts, before) do
      ^g = parent(c)
      ^bytes = port_bytes(port)
      %{timers: timers, state: %{active: nil, reading: reading}} = :sys.get_state(pid)
      true = map_size(timers) == 0
      true = MapSet.size(reading) == 0

      log(%{
        idle_ms: 1000,
        port_delta: [0, 0],
        endpoint: info(pid),
        session: info(session),
        guardian: os(g),
        guest: os(c)
      })
    end

    if n == 1, do: trials(lang, hd(clients), hd(hosts))

    if n > 1 do
      {time, _} =
        :timer.tc(fn ->
          parallel(lang, clients)
        end)

      log(%{language: lang, parallel: n, calls: n * 100, elapsed_us: time})
    end

    for {pid, _} <- clients do
      {:ok, %{cleanup: {:confirmed, @scope}}} = SnakeBridge.Direct.stop(pid)
    end

    host("stopped-#{lang}-#{n}")
  end

  defp parallel(lang, clients) do
    batch = fn ctx -> for _ <- 1..100, do: scalar(lang, ctx) end

    tasks =
      for {_, ctx} <- clients,
          do: Task.async(fn -> batch.(ctx) end)

    Task.await_many(tasks, 30_000)
  end

  def scalar("python", ctx), do: {:ok, 3.0} = PyExample.sqrt(ctx, 9)
  def scalar("rust", ctx), do: {:ok, 81} = RustExample.square(ctx, 9)

  def trials(lang, {pid, ctx}, {pid, session, port, g, c}) do
    ids = [System.pid(), g, c]
    api = if lang == "python", do: PyExample, else: RustExample
    cases = trial_cases(lang, ctx)

    for instrumented <- [false, true] do
      trace =
        if instrumented do
          start_trace(pid, session)
        end

      for item <- cases do
        measure(lang, item, trace, [pid, session], port, ids)
      end

      if trace, do: :trace.session_destroy(trace)
    end

    %{status: :completed} = api.pressure_outcome(ctx, 0)
  end

  defp measure(lang, {label, size, count, call}, trace, pids, port, ids) do
    instrumented = not is_nil(trace)
    for _ <- 1..3, do: call.()
    if trace, do: delivered(trace, pids)
    flush(%{})

    # Three uninstrumented trials measure latency; one traced trial checks
    # the exact wire and binding invariants without repeating that witness.
    trials = if instrumented, do: 1, else: 3

    batch = fn -> for _ <- 1..count, do: elem(:timer.tc(call), 0) end

    for trial <- 1..trials do
      cpu0 = cpu(ids)
      b = port_bytes(port)
      {wall, samples} = :timer.tc(batch)
      deltas = Enum.zip_with(cpu(ids), cpu0, &-/2)
      times = Enum.sort(samples)

      percentiles = percentiles(times, count)

      if trace, do: delivered(trace, pids)

      counts = flush(%{})

      if instrumented do
        verify_frames(counts, label, count)
      end

      log(%{
        language: lang,
        metric: label,
        trial: trial,
        count: count,
        instrumented: instrumented,
        wall_us: wall,
        per_second: round(count * 1_000_000 / wall),
        useful_input: size * count,
        cpu_ticks: deltas,
        percentiles_us: percentiles,
        port_bytes: Enum.zip_with(port_bytes(port), b, &-/2),
        counts: counts
      })
    end
  end

  defp percentiles(times, count) do
    for p <- [50, 95, 99],
        do: if(count * (100 - p) >= 100, do: Enum.at(times, ceil(count * p / 100) - 1))
  end

  defp trial_cases(lang, ctx) do
    items = Enum.to_list(128..1//-1)
    sorted = Enum.reverse(items)
    list = if lang == "python", do: &PyExample.sort_outcome/2, else: &RustExample.order_outcome/2

    failure =
      if lang == "python",
        do: fn -> PyExample.sqrt_outcome(ctx, -1) end,
        else: fn -> RustExample.square_outcome(ctx, 1_099_511_627_776) end

    bytes =
      byte_cases(lang, ctx)

    name = if lang == "python", do: "sqrt", else: "square"
    expected_scalar = if lang == "python", do: 3.0, else: 81

    %{"ref" => ref, "parameters" => [%{"name" => slot}]} =
      File.read!("generated/#{lang}.json")
      |> JSON.decode!()
      |> Enum.find(&(&1["name"] == name))

    worker = fn ->
      id = fn n -> Base.encode16(:crypto.strong_rand_bytes(n), case: :lower) end

      req = %Snakepit.Core.Request{
        request_id: id.(16),
        attempt_id: id.(16),
        budget_ms: ctx.budget_ms,
        trace: %Snakepit.Core.Trace{trace_id: id.(16), span_id: id.(8)},
        operation: %Snakepit.Core.Invocation{ref: ref, input: %{slot => 9}}
      }

      result = ctx.executor.invoke(ctx.target, req, ctx.executor_options)
      %{value: ^expected_scalar} = Settlement.resolve(req, {:ok, result})
    end

    [
      {"worker", 8, 200, worker},
      {"runtime", 8, 200,
       fn ->
         %{value: ^expected_scalar} = SnakeBridge.Runtime.call(ctx, ref, %{slot => 9}, :copy)
       end},
      {"scalar", 8, 200, fn -> scalar(lang, ctx) end},
      {"collection", 1024, 50, fn -> %{value: ^sorted} = list.(ctx, items) end},
      {"error", 0, 50, fn -> %{error: %{code: "foreign_error"}} = failure.() end},
      {"scope-cycle", 3, 15, fn -> Live.resources(lang, ctx) end} | bytes
    ]
  end

  defp verify_frames(counts, label, count) do
    frames = if label == "scope-cycle", do: count * 5, else: count
    true = counts[:encode] == frames and counts[:decode] == frames
    true = is_nil(counts[:bind]) and is_nil(counts[:resolve])
  end

  defp start_trace(pid, session) do
    t = :trace.session_create(:measure, self(), [])
    for p <- [pid, session], do: :trace.process(t, p, true, [:call])

    for mfa <- [
          {SnakeBridge.Launch, :resolve, 1},
          {Sub.Channel, :bind, 2},
          {Snakepit.Core.Frame, :encode, 1},
          {Snakepit.Core.Frame, :decode, 2},
          {Sub.Channel, :submit, 4}
        ],
        do: 1 = :trace.function(t, mfa, true, [:local])

    t
  end

  defp byte_cases(lang, ctx) do
    for size <- [1024, 65_536, 1_048_576] do
      data = :binary.copy(<<17>>, size)
      arg = %Bytes{data: data}

      expected =
        if lang == "python", do: :zlib.compress(data), else: :binary.copy(<<238>>, size)

      op =
        if lang == "python",
          do: &PyExample.compress_outcome/2,
          else: &RustExample.invert_outcome/2

      {"bytes-#{size}", size, if(size == 1_048_576, do: 10, else: 50),
       fn -> %{value: %Bytes{data: ^expected}} = op.(ctx, arg) end}
    end
  end

  def contention(lang) do
    api = if lang == "python", do: PyExample, else: RustExample

    for trial <- 1..3 do
      {pid, ctx} = Live.start(lang, "contention")
      {_, session, _, g, c} = facts({pid, ctx}, lang)
      ref = Process.monitor(pid)
      guest = os(c)
      guardian = os(g)

      call = fn -> api.barrier_outcome(%{ctx | budget_ms: 500}, "") end
      {task, witness} = ContractBarrier.start(pid, fn -> :timer.tc(call) end)

      %{table: {table, 1}} = :sys.get_state(pid)

      log(%{
        language: lang,
        active: true,
        endpoint: info(pid),
        session: info(session),
        guest_before: guest,
        guardian_before: guardian,
        gate_words: :ets.info(table, :memory),
        slots: :ets.info(table, :size)
      })

      samples = busy_samples(api, ctx)

      {elapsed, %{status: :unknown}} = Task.await(task)

      receive do
        {:DOWN, ^ref, :process, ^pid, _} -> :ok
      after
        10_000 -> raise "endpoint still active"
      end

      :ok = ContractBarrier.exited!(witness)

      log(%{
        language: lang,
        trial: trial,
        timeout_us: elapsed,
        busy_count: 128,
        busy_us: Enum.map([63, 121, 126], &Enum.at(samples, &1))
      })
    end
  end

  defp busy_samples(api, ctx) do
    for _ <- 1..128 do
      {us, %{status: :rejected, error: %{code: :busy}}} =
        :timer.tc(fn -> api.pressure_outcome(ctx, 0) end)

      us
    end
    |> Enum.sort()
  end

  defp delivered(trace, pids) do
    for pid <- pids do
      marker = :trace.delivered(trace, pid)

      receive do
        {:trace_delivered, ^pid, ^marker} -> :ok
      after
        5000 -> raise "incomplete trace"
      end
    end
  end

  defp flush(counts) do
    receive do
      {:trace, _, :call, {_, f, _}} -> flush(Map.update(counts, f, 1, &(&1 + 1)))
    after
      0 -> counts
    end
  end
end

mode =
  case System.argv() do
    [] -> :inventory
    ["--contention"] -> :contention
    _ -> raise ArgumentError, "usage: measure.exs [--contention]"
  end

Measure.host("host")
{:ok, _} = Application.ensure_all_started(:snakebridge_contracts)
Measure.host("zero")

case mode do
  :inventory ->
    for lang <- ["rust", "python"], n <- [1, 2, 8], do: Measure.inventory(lang, n)

  :contention ->
    for lang <- ["rust", "python"], do: Measure.contention(lang)
end
