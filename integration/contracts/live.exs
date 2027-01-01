{:ok, _} = Application.ensure_all_started(:snakebridge_contracts)
Code.require_file("fixtures/live.exs", __DIR__)
scope = Sub.Channel.containment()

for lang <- ["rust", "python"], n <- [1, 2, 8] do
  clients = for i <- 1..n, do: Live.start(lang, "client-#{i}")

  tasks =
    for {_, ctx} <- clients,
        do:
          Task.async(fn ->
            Live.check(lang, ctx)
            Live.resources(lang, ctx)
          end)

  Task.await_many(tasks, 30_000)

  if n == 1 do
    [{_, ctx}] = clients
    api = if lang == "python", do: PyExample, else: RustExample
    %{status: :completed, error: nil} = api.pressure_outcome(ctx, 2_097_152)
  end

  for {pid, _} <- clients,
      do: {:ok, %{cleanup: {:confirmed, ^scope}}} = SnakeBridge.Direct.stop(pid)

  IO.puts(inspect({lang, n, :passed}))
end
