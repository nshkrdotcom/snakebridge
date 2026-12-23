{:ok, _} = Application.ensure_all_started(:snakebridge)
{:ok, _} = Application.ensure_all_started(:snakepit_sub)
Code.require_file("fixtures/live.exs", __DIR__)
scope = SubCore.Channel.containment()

for lang <- ["python", "rust"] do
  profile = Live.profile(lang)
  {:error, _} = SnakeBridge.start_link(profile: profile, pool: true)
  before = MapSet.new(Process.list())
  ports = length(Port.list())

  {:ok, pid} =
    SnakeBridge.start_link(
      custody: %{provider: Snakepit.Sub.Binding},
      pool: false,
      profile: profile
    )

  try do
    :ok = SnakeBridge.await_ready(pid, 10000)
    {:ok, ctx} = SnakeBridge.context(pid)
    Live.check(lang, ctx)
    Live.resources(lang, ctx)

    call =
      if lang == "python",
        do: fn -> {:ok, 3.0} = PyExample.sqrt(ctx, 9) end,
        else: fn -> {:ok, 81} = RustExample.square(ctx, 9) end

    for trial <- 1..3 do
      {us, _} = :timer.tc(fn -> for _ <- 1..200, do: call.() end)

      IO.puts(
        JSON.encode!(%{
          profile: "full_pool_false",
          language: lang,
          trial: trial,
          count: 200,
          wall_us: us
        })
      )
    end

    [{:process, session}] = elem(Process.info(pid, :monitors), 1)
    extra = MapSet.difference(MapSet.new(Process.list()), before)
    true = extra == MapSet.new([pid, session])
    true = length(Port.list()) == ports + 1

    {:ok, second} =
      SnakeBridge.start_link(
        custody: %{provider: Snakepit.Sub.Binding},
        pool: false,
        profile: profile
      )

    try do
      :ok = SnakeBridge.await_ready(second, 10_000)

      members =
        for client <- [pid, second] do
          {:ok, member} = SnakeBridge.Direct.member(client)
          member
        end

      {:ok, pool} = Snakepit.Pool.start_link(members: members)

      try do
        {:ok, target, executor, options} = Snakepit.Pool.context(pool)
        {:ok, pooled} = SnakeBridge.context(target, executor: executor, executor_options: options)
        api = if lang == "python", do: PyExample, else: RustExample
        %{value: a} = api.pressure_outcome(pooled, 0)
        %{value: b} = api.pressure_outcome(pooled, 0)
        true = is_integer(a) and is_integer(b) and a != b
        Live.check(lang, pooled)
        Live.resources(lang, pooled)
        %{active: 0, queued: 0} = Snakepit.Pool.status(pool)
        IO.inspect({lang, :two_members, :passed})
      after
        GenServer.stop(pool)
      end
    after
      {:ok, %{cleanup: {:confirmed, ^scope}}} = SnakeBridge.stop(second)
    end

    call.()
  after
    {:ok, %{cleanup: {:confirmed, ^scope}}} = SnakeBridge.stop(pid)
  end

  IO.inspect({lang, :pool_disabled, :passed})
end
