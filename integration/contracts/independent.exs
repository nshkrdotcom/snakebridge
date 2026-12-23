Code.require_file("custody.exs")
s = Application.fetch_env!(:markdown_examples, :custody)
File.cd!("../integration/contracts")
remote = s["route"] == "agent"
root = if remote, do: s["records"], else: Path.expand("generated")
for lang <- ["python", "rust"], do: Code.require_file(Path.join(root, "lib/#{lang}.ex"))
Code.require_file("fixtures/live.exs")
Code.require_file("fixtures/wire.exs")
alias SnakeBridge.Direct

defmodule Probe do
  def await_renewal(pid) do
    tag = make_ref()

    observer = fn parent, event, _ ->
      case event do
        {:noreply, %{lease: %{seq: seq}}} when seq > 1 -> send(parent, tag)
        _ -> :ok
      end

      parent
    end

    :ok = :sys.install(pid, {observer, self()})

    try do
      if :sys.get_state(pid).lease.seq == 1 do
        receive do
          ^tag -> :ok
        after
          10_000 -> raise "lease renewal did not complete"
        end
      end

      %{lease: %{seq: seq, pending: false}} = :sys.get_state(pid)
      seq
    after
      :sys.remove(pid, observer)
    end
  end

  def measure(lang, ctx, api) do
    for trial <- 1..3 do
      {total, times} =
        :timer.tc(fn ->
          for _ <- 1..100 do
            {us, %{status: :completed, value: answer}} =
              :timer.tc(fn ->
                if api == PyExample,
                  do: api.sqrt_outcome(ctx, 9),
                  else: api.square_outcome(ctx, 9)
              end)

            true = answer == if(api == PyExample, do: 3.0, else: 81)
            us
          end
        end)

      IO.inspect({lang, trial, total, Enum.map([49, 94, 98], &Enum.at(Enum.sort(times), &1))})
    end
  end
end

[step | rest] = System.argv()

for lang <- if(step == "cut", do: [hd(rest)], else: ["rust", "python"]) do
  api = if lang == "python", do: PyExample, else: RustExample

  base =
    if remote,
      do: %{language: lang, exports: Path.join(root, lang <> ".json"), digest: api.digest()},
      else: Live.profile(lang)

  {profile, c} = MarkdownCustody.resolve(s, base)

  c =
    Map.merge(c, %{
      record:
        Path.join(
          c.record,
          lang <> "-" <> if(step == "recover", do: "crash", else: step) <> ".json"
        ),
      lease_ms: if(step in ["crash", "recover"], do: 12000, else: 30000)
    })

  scope = c.containment

  if step == "recover" do
    {:ok, rec} = Snakepit.Managed.Intent.load(c.record)
    sid = Base.decode16!(rec["anchor"]["session_id"], case: :lower)
    {:ok, row} = SubInd.inspect(c.client, c.namespace, sid)
    %{"attachment_epoch" => "1", "record" => %{"phase" => "sealed", "locked" => true}} = row
    {:ok, %{cleanup: {:confirmed, ^scope}} = proof} = Direct.reclaim(c)
    :cancelled = proof.termination_reason
    false = File.exists?(c.record)
    IO.inspect({lang, :recovered, scope})
  else
    {cold, {pid, ctx}} = :timer.tc(fn -> Live.ready([profile: profile, custody: c], 12000) end)
    %{value: rootpid} = api.pressure_outcome(ctx, 0)
    state = :sys.get_state(pid)

    IO.inspect(
      {lang, :ready, rootpid, cold, Base.encode16(state.sid, case: :lower), state.lease.seq}
    )

    case step do
      "crash" ->
        Live.resources(lang, ctx)
        Process.unlink(pid)
        Process.put({:pid, lang}, pid)

      "cut" ->
        [_, port] = rest
        task = Task.async(fn -> api.barrier_outcome(ctx, String.to_integer(port)) end)
        %{status: :unknown} = Task.await(task, 14000)
        %{status: :rejected} = api.pressure_outcome(ctx, 0)
        true = File.exists?(c.record)
        IO.puts("lost after effect")
        "continue" = String.trim(IO.gets(""))
        {:ok, %{cleanup: {:confirmed, ^scope}} = proof} = Direct.reclaim(c)
        IO.inspect({lang, :termination, proof.termination_reason})
        IO.inspect({lang, :recovered, scope})

      "live" ->
        %{status: :rejected, error: %{code: :insufficient_lease}} =
          api.pressure_outcome(%{ctx | budget_ms: c.lease_ms}, 0)

        Live.check(lang, ctx)
        Live.resources(lang, ctx)
        %{value: ^rootpid} = api.pressure_outcome(ctx, 2_097_152)
        Probe.measure(lang, ctx, api)
        WireTrial.run(lang, pid, ctx)
        {:ok, %{cleanup: {:confirmed, ^scope}}} = Direct.stop(pid)
        IO.inspect({lang, :passed, scope})
    end
  end
end

if step == "crash" do
  for lang <- ["python", "rust"] do
    IO.inspect({lang, :renewed, Probe.await_renewal(Process.get({:pid, lang}))})
  end

  IO.puts("controller halt")
  System.halt(0)
end
