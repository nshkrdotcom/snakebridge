defmodule PooledConsumer do
  @moduledoc false
  alias SnakeBridge.Direct

  def verify do
    settings = Application.fetch_env!(:markdown_examples, :custody)

    for {lang, api} <- [{"rust", RustMarkdown}, {"python", PythonMarkdown}] do
      profile = SnakeBridge.Launch.profile!("generated/releases", lang, api.digest())
      {^profile, custody} = MarkdownCustody.resolve(settings, profile)
      record = Path.join(custody.record, lang <> ".json")
      {:ok, pid} = Direct.start_link(profile: profile, custody: %{custody | record: record})

      try do
        :ok = Direct.await_ready(pid, 10_000)
        {:ok, pinned} = Direct.context(pid)
        {:ok, member} = Direct.member(pid)
        {:ok, pool} = Snakepit.Pool.start_link(members: [member])

        html =
          try do
            {:ok, target, executor, options} = Snakepit.Pool.context(pool)

            {:ok, ctx} =
              SnakeBridge.context(target, executor: executor, executor_options: options)

            {:ok, html} = api.render(ctx, "# One")
            true = String.trim(html) == "<h1>One</h1>"
            %{active: 0, queued: 0} = Snakepit.Pool.status(pool)
            html
          after
            GenServer.stop(pool)
          end

        {:ok, ^html} = api.render(pinned, "# One")
      after
        scope = custody.containment
        {:ok, %{cleanup: {:confirmed, ^scope}}} = Direct.stop(pid)
      end

      false = File.exists?(record)
      IO.puts("#{lang} · Independent checkout and pinned reuse after pool exit passed")
    end
  end
end
