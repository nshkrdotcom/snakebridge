Code.require_file("custody.exs")
s = Application.fetch_env!(:snakebridge_examples, :custody)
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
        {:noreply, %{state: %{lease: %{seq: seq, pending: false}}}} when seq > 1 ->
          send(parent, {tag, seq})

        _ ->
          :ok
      end

      parent
    end

    :ok = :sys.install(pid, {observer, self()})

    try do
      case :sys.get_state(pid) do
        %{state: %{lease: %{seq: seq, pending: false}}} when seq > 1 ->
          seq

        _ ->
          receive do
            {^tag, seq} -> seq
          after
            10_000 -> raise "lease renewal did not complete"
          end
      end
    after
      :sys.remove(pid, observer)
    end
  end

  def measure(lang, ctx, api) do
    call = fn ->
      if api == PyExample, do: api.sqrt_outcome(ctx, 9), else: api.square_outcome(ctx, 9)
    end

    expected = if api == PyExample, do: 3.0, else: 81

    batch = fn ->
      for _ <- 1..100 do
        {us, %{status: :completed, value: answer}} =
          :timer.tc(call)

        true = answer == expected
        us
      end
    end

    for trial <- 1..3 do
      {total, times} =
        :timer.tc(batch)

      IO.puts(
        inspect({lang, trial, total, Enum.map([49, 94, 98], &Enum.at(Enum.sort(times), &1))})
      )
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

  {profile, c} = ExampleCustody.resolve(s, base)

  c =
    Map.merge(c, %{
      record:
        Path.join(
          c.record,
          lang <> "-" <> if(step == "recover", do: "crash", else: step) <> ".json"
        ),
      lease_ms: if(step in ["crash", "recover"], do: 12_000, else: 30_000)
    })

  scope = c.containment

  if step == "recover" do
    {:ok, rec} = Snakepit.Managed.Intent.load(c.record)
    anchor = rec["anchor"]
    lease = rec["ttl"]
    sid_hex = anchor["session_id"]
    generation = anchor["generation"]
    claim = rec["claim"]
    scope_name = Atom.to_string(scope)
    sid = Base.decode16!(sid_hex, case: :lower)
    {:ok, row} = SubInd.inspect(c.client, c.namespace, sid)

    %{
      "anchor" => ^anchor,
      "lease_ms" => ^lease,
      "record" => %{"session" => ^sid_hex, "incarnation" => ^generation, "scope" => ^scope_name}
    } =
      row

    # This crash history reached readiness: never_started is not acceptable.
    observed =
      case row do
        %{
          "attachment_epoch" => "1",
          "attach_id" => ^claim,
          "record" => %{"phase" => "sealed", "locked" => true}
        } ->
          :sealed

        %{
          "attachment_epoch" => nil,
          "attach_id" => nil,
          "record" => %{"phase" => "settled", "locked" => false}
        } ->
          :settled
      end

    {:ok, %{cleanup: {:confirmed, ^scope}, containment_actual: ^scope} = proof} =
      Direct.reclaim(c)

    # Lease expiry can settle the record after the inspection above. Reclaim
    # takes its own fresh observation; its terminal path proves containment
    # cleanup without manufacturing a root-process termination reason.
    evidence =
      case Map.fetch(proof, :termination_reason) do
        {:ok, reason} when reason in [:cancelled, :owner_down] -> {:root_termination, reason}
        :error -> :terminal_record
      end

    false = File.exists?(c.record)
    IO.puts(inspect({lang, :recovered, scope, observed, evidence}))
  else
    {cold, {pid, ctx}} = :timer.tc(fn -> Live.ready([profile: profile, custody: c], 12_000) end)
    %{value: rootpid} = api.pressure_outcome(ctx, 0)
    state = :sys.get_state(pid).state

    IO.puts(
      inspect(
        {lang, :ready, rootpid, cold, Base.encode16(state.sid, case: :lower), state.lease.seq}
      )
    )

    case step do
      "crash" ->
        Live.resources(lang, ctx)
        Process.unlink(pid)
        Process.put({:pid, lang}, pid)

      "cut" ->
        [_, marker] = rest
        true = marker != ""
        task = Task.async(fn -> api.barrier_outcome(ctx, marker) end)
        %{status: :unknown} = Task.await(task, 14_000)
        %{status: :rejected} = api.pressure_outcome(ctx, 0)
        true = File.exists?(c.record)
        IO.puts("lost after effect")
        "continue" = String.trim(IO.gets(""))
        {:ok, %{cleanup: {:confirmed, ^scope}} = proof} = Direct.reclaim(c)
        IO.puts(inspect({lang, :termination, proof.termination_reason}))
        IO.puts(inspect({lang, :recovered, scope}))

      "live" ->
        %{status: :rejected, error: %{code: :insufficient_lease}} =
          api.pressure_outcome(%{ctx | budget_ms: c.lease_ms}, 0)

        Live.check(lang, ctx)
        Live.resources(lang, ctx)
        %{value: ^rootpid} = api.pressure_outcome(ctx, 2_097_152)
        Probe.measure(lang, ctx, api)
        WireTrial.run(lang, pid, ctx)
        {:ok, %{cleanup: {:confirmed, ^scope}}} = Direct.stop(pid)
        IO.puts(inspect({lang, :passed, scope}))
    end
  end
end

if step == "crash" do
  for lang <- ["python", "rust"] do
    IO.puts(inspect({lang, :renewed, Probe.await_renewal(Process.get({:pid, lang}))}))
  end

  IO.puts("controller halt")
  System.halt(0)
end
