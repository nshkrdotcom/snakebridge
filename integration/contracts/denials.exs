Code.require_file("custody.exs")
s = Application.fetch_env!(:markdown_examples, :custody)
dir = s["records"]
alias SubInd, as: I
alias SubInd.Transport.Agent

defmodule Witness.Intent do
  # The actual durable store must finish before the adapter may submit prepare.
  def reserve(path, record) do
    with :ok <- Snakepit.Managed.Intent.reserve(path, record),
         {:ok, ^record} <- Snakepit.Managed.Intent.load(path) do
      send(self(), {:intent_persisted, path, record})
      :ok
    end
  end
end

defmodule Witness do
  def id, do: :crypto.strong_rand_bytes(16)
  def hex(b), do: Base.encode16(b, case: :lower)

  def claim(c, n, attach_id \\ nil),
    do: %{
      client: c,
      mode: if(n == 0, do: "connect", else: "takeover"),
      expected_epoch: if(n > 0, do: to_string(n)),
      attach_id: attach_id || hex(id()),
      trace: nil
    }

  def at, do: System.monotonic_time(:millisecond) + 10000

  # Adapter state is opaque. Feed observed native messages through its public
  # normalization seam; do not invoke private acquisition-stage helpers.
  def step(state, deadline) do
    receive do
      message ->
        case Snakepit.Sub.Independent.message(state, message) do
          :unmatched -> step(state, deadline)
          {next, events} -> {next, events}
        end
    after
      max(0, deadline - System.monotonic_time(:millisecond)) ->
        raise "custody transition deadline"
    end
  end

  def refused(state, events, token, deadline) do
    if Enum.any?(events, &match?({:acquired, ^token, _}, &1)),
      do: raise("denied profile acquired custody")

    case Enum.find(events, &match?({:failed, ^token, _}, &1)) do
      {:failed, ^token, failure} ->
        {state, failure}

      nil ->
        {next, effects} = step(state, deadline)
        refused(next, effects, token, deadline)
    end
  end
end

for lang <- ["python", "rust"] do
  export = Path.join(dir, lang <> ".json")

  {p, c} =
    MarkdownCustody.resolve(s, %{
      language: lang,
      exports: export,
      digest: Witness.hex(:crypto.hash(:sha256, File.read!(export)))
    })

  c = %{c | record: Path.join(dir, lang <> "-ambiguous.json")}
  n = c.namespace
  cl = c.client
  scope = c.containment
  {:ok, %{argv: args, deployment: digest}} = SnakeBridge.Launch.resolve(p)

  plan = %{
    custody: Map.delete(c, :provider),
    exe: nil,
    argv: args,
    ttl: 30000,
    hard_ms: 120_000,
    containment: scope,
    store: Witness.Intent,
    digest: digest,
    release: p.digest
  }

  {:ok, %{"agent_instance_id" => instance}} = I.capabilities(cl, n)
  {:ok, %{"capacity" => %{"records" => before_count}}} = I.admission(cl, n)

  alt = %{
    cl
    | route: %{
        cl.route
        | certfile: Path.join(dir, "other.pem"),
          keyfile: Path.join(dir, "other.key")
      }
  }

  {:error, _} = I.capabilities(alt, n)
  {:error, _} = I.capabilities(%{cl | host: "wrong.test"}, n)
  {:error, _} = I.capabilities(cl, Witness.id())

  for {other, index} <-
        Enum.with_index([
          %{c | client: put_in(cl.route.profiles[lang], String.duplicate("0", 64))},
          %{c | profile: "bad"}
        ]) do
    record = Path.join(dir, lang <> "-denied-#{index}.json")
    false = File.exists?(record)
    other = other |> Map.delete(:provider) |> Map.put(:record, record)
    token = make_ref()
    deadline = Witness.at()

    {state, events} =
      Snakepit.Sub.Independent.begin(%{plan | custody: other}, Witness.id(), deadline, token)

    {state, %{reason: %Snakepit.Core.Error{}}} = Witness.refused(state, events, token, deadline)
    :ok = Snakepit.Sub.Independent.terminate(state)
    false = File.exists?(record)
  end

  {:ok,
   %{"capacity" => %{"records" => ^before_count, "sealed" => 0, "prepared" => 0, "reserved" => 0}}} =
    I.admission(cl, n)

  IO.inspect({:denied, lang, instance, :peer, :host, :namespace, :profile, :executable})

  token = make_ref()
  deadline = Witness.at()
  false = File.exists?(c.record)

  {state, [{:accepted, ^token}]} =
    Snakepit.Sub.Independent.begin(plan, Witness.id(), deadline, token)

  false = File.exists?(c.record)
  {state, []} = Witness.step(state, deadline)

  record =
    receive do
      {:intent_persisted, path, record} when path == c.record -> record
    after
      0 -> raise "prepare submitted without durable intent witness"
    end

  {:ok, ^record} = Snakepit.Managed.Intent.load(c.record)
  {:ok, a} = Snakepit.Managed.Intent.anchor(record)
  raw = Base.decode64!(record["raw"])

  receive do
    {:sub_reply, _, {:ok, ^a}} -> :ok
  after
    max(0, deadline - System.monotonic_time(:millisecond)) -> raise "prepare receipt missing"
  end

  # Deliberately cut after the real prepare receipt but before feeding it to
  # the adapter, so its automatic connect/START cannot execute. The durable
  # original anchor and exact bytes own the following raw START receipt cut.
  :ok = Snakepit.Sub.Independent.terminate(state)
  attach_at = Witness.at()

  {:ok, _, conn} =
    Agent.attach(a, Witness.claim(cl, 0, record["claim"]), attach_at, attach_at, self())

  :ok = :ssl.setopts(conn.port, active: false, packet: 0)

  payload =
    "{\"op_id\":\"" <>
      Witness.hex(a.operation_id) <>
      "\",\"spec_digest\":\"" <> a.digest <> "\",\"spec\":" <> raw <> "}"

  {:ok, frame} = SubCore.Wire.encode(:start, 4, 1, {:encoded, payload}, :binary.copy(<<1>>, 48))
  :ok = :ssl.send(conn.port, <<byte_size(frame)::32, frame::binary>>)
  {:ok, <<len::32>>} = :ssl.recv(conn.port, 4, 10000)
  true = len > 0
  :ssl.close(conn.port, 0)

  {:ok, %{"record" => %{"phase" => "sealed"}, "attachment_epoch" => "1"}} =
    I.inspect(cl, n, a.handle.id)

  takeover_at = Witness.at()
  {:ok, _, new} = Agent.attach(a, Witness.claim(cl, 1), takeover_at, takeover_at, self())
  I.Transport.close(new)
  stale_at = System.monotonic_time(:millisecond) + 5000
  {:error, _} = Agent.attach(a, Witness.claim(cl, 1), stale_at, stale_at, self())
  {:ok, %{"attachment_epoch" => "2"}} = I.inspect(cl, n, a.handle.id)
  {:ok, %{cleanup: {:confirmed, ^scope}}} = SnakeBridge.Direct.reclaim(c)

  IO.inspect(
    {:lost_start_receipt, lang, Witness.hex(a.handle.id), :takeover, :stale_rejected, scope}
  )
end
