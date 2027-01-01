defmodule PooledConsumer do
  @moduledoc false
  alias SnakeBridge.Direct

  def verify do
    settings = Application.fetch_env!(:snakebridge_examples, :custody)

    for {lang, api} <- [{"rust", RustExamples}, {"python", PythonExamples}] do
      {:ok, profile} = SnakeBridge.Launch.profile("generated/releases", lang, api.digest())
      {^profile, custody} = ExampleCustody.resolve(settings, profile)

      verify_pair(profile, custody, lang, api)

      IO.puts("#{lang} · two Independent workers and pinned reuse after pool exit passed")
    end
  end

  defp verify_pair(profile, custody, lang, api) do
    with_member(profile, custody, lang <> "-first", fn first ->
      {:ok, pinned} = Direct.context(first)

      with_member(profile, custody, lang <> "-second", fn second ->
        check_pool(api, [first, second])
      end)

      {:ok, html} = api.render(pinned, "# One")
      true = String.trim(html) == "<h1>One</h1>"
    end)
  end

  defp check_pool(api, clients) do
    members =
      Enum.map(clients, fn pid ->
        {:ok, member} = Direct.member(pid)
        member
      end)

    {:ok, pool} = Snakepit.Pool.start_link(members: members)

    try do
      {:ok, target, executor, options} = Snakepit.Pool.context(pool)
      {:ok, ctx} = SnakeBridge.context(target, executor: executor, executor_options: options)

      workers =
        for _ <- members do
          outcome = api.render_outcome(ctx, "# One")
          {:ok, html} = SnakeBridge.Result.project(outcome)
          true = String.trim(html) == "<h1>One</h1>"
          outcome.worker
        end

      true =
        MapSet.new(workers, & &1.worker_id) == MapSet.new(members, & &1.eligibility.worker_id)

      2 = MapSet.size(MapSet.new(workers, & &1.incarnation_id))
      %{active: 0, queued: 0} = Snakepit.Pool.status(pool)
    after
      GenServer.stop(pool)
    end
  end

  defp with_member(profile, custody, name, check) do
    record = Path.join(custody.record, name <> ".json")

    {:ok, pid} =
      Direct.start_link(
        FixtureInstallation.options(profile: profile, custody: %{custody | record: record})
      )

    try do
      :ok = Direct.await_ready(pid, 10_000)
      check.(pid)
    after
      scope = custody.containment
      {:ok, %{cleanup: {:confirmed, ^scope}}} = Direct.stop(pid)
      false = File.exists?(record)
    end
  end
end
