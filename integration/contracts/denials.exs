Code.require_file("custody.exs")
s = Application.fetch_env!(:markdown_examples, :custody)
dir = s["records"]
alias SubInd, as: I
alias SubInd.Transport.Agent

defmodule Witness do
  def id, do: :crypto.strong_rand_bytes(16)
  def hex(b), do: Base.encode16(b, case: :lower)

  def claim(c, n),
    do: %{
      client: c,
      mode: if(n == 0, do: "connect", else: "takeover"),
      expected_epoch: if(n > 0, do: to_string(n)),
      attach_id: hex(id()),
      trace: nil
    }

  def at, do: System.monotonic_time(:millisecond) + 10000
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
  {:ok, _, _, _, args, digest} = SnakeBridge.Launch.remote(p)

  plan = %{
    custody: c,
    session: Witness.id(),
    exe: nil,
    argv: args,
    ttl: 30000,
    hard_ms: 120_000,
    store: Snakepit.Managed.Intent,
    digest: digest,
    release: p.digest
  }

  {:pending, t, step} = Snakepit.Sub.Independent.start(plan, Witness.at())
  {:ok, a, raw} = r = I.await(t, 10000)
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

  for other <- [
        %{c | client: put_in(cl.route.profiles[lang], String.duplicate("0", 64))},
        %{c | profile: "bad"}
      ] do
    {:pending, t, _} = Snakepit.Sub.Independent.start(%{plan | custody: other}, Witness.at())
    {:error, _} = I.await(t, 10000)
  end

  {:ok,
   %{"capacity" => %{"records" => ^before_count, "sealed" => 0, "prepared" => 0, "reserved" => 0}}} =
    I.admission(cl, n)

  IO.inspect({:denied, lang, instance, :peer, :host, :namespace, :profile, :executable})
  {:pending, t, _} = Snakepit.Sub.Independent.advance(step, r, Witness.at())
  {:ok, ^a} = I.await(t, 10000)
  {:ok, _, conn} = Agent.attach(a, Witness.claim(cl, 0), 10000, self())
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

  {:ok, _, new} = Agent.attach(a, Witness.claim(cl, 1), 10000, self())
  I.Transport.close(new)
  {:error, _} = Agent.attach(a, Witness.claim(cl, 1), 5000, self())
  {:ok, %{"attachment_epoch" => "2"}} = I.inspect(cl, n, a.handle.id)
  {:ok, %{cleanup: {:confirmed, ^scope}}} = SnakeBridge.Direct.reclaim(c)

  IO.inspect(
    {:lost_start_receipt, lang, Witness.hex(a.handle.id), :takeover, :stale_rejected, scope}
  )
end
