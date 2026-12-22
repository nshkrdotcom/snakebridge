{:ok, _} = Application.ensure_all_started(:snakebridge)
Code.require_file("fixtures/live.exs", __DIR__)
scope = Snakepit.Sub.Binding.containment()

for lang <- ["python", "rust"] do
  profile = Live.profile(lang)
  {:error, _} = SnakeBridge.start_link(profile: profile, pool: true)
  before = MapSet.new(Process.list())
  ports = length(Port.list())
  {:ok, pid} = SnakeBridge.start_link(pool: false, profile: profile)
  :ok = SnakeBridge.await_ready(pid, 10000)
  {:ok, ctx} = SnakeBridge.context(pid)
  Live.check(lang, ctx)
  Live.resources(lang, ctx)

  call =
    if lang == "python",
      do: fn -> %{value: 3.0} = PyExample.sqrt(ctx, [9], %{}) end,
      else: fn -> %{value: 81} = RustExample.square(ctx, [9], %{}) end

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
  {:ok, %{cleanup: {:confirmed, ^scope}}} = SnakeBridge.stop(pid)
  IO.inspect({lang, :pool_disabled, :passed})
end
