defmodule Render do
  @moduledoc false
  @compile {:no_warn_undefined, MarkdownCustody}
  alias SnakeBridge.Direct

  def main(args, channel) do
    settings = Application.get_env(:markdown_examples, :custody)

    case settings do
      nil -> IO.puts("Direct · Linked · local")
      %{"route" => "local"} -> IO.puts("Direct · Independent · local")
      %{"route" => "agent", "host" => host} -> IO.puts("Direct · Independent on #{host}")
    end

    Enum.each(Enum.chunk_every(args, 2), fn [lang, sample] ->
      run(lang, sample, settings, channel)
    end)
  end

  defp run(lang, sample, settings, channel) do
    {name, api} =
      case lang do
        "python" ->
          {"Python Markdown", PythonMarkdown}

        "rust" ->
          {"Rust pulldown-cmark", RustMarkdown}
      end

    profile = %{
      language: lang,
      exports: Path.expand("generated/#{lang}.json"),
      digest: api.digest()
    }

    {deployment, custody} = deployment(settings, profile, lang, api)
    profile = {deployment, custody, channel}

    case sample do
      "both" ->
        {^deployment, %{client: %{route: :local}}, ^channel} = profile

        both(profile, api, name)

      "basic" ->
        IO.puts("\n#{name} / Basic · 1 guest · 1 call")

        with_clients(profile, 1, fn [ctx] ->
          {_, _, result} =
            render(api, ctx, "# Hello, **Elixir**!", "<h1>Hello, <strong>Elixir</strong>!</h1>")

          IO.puts("  #{result}")
        end)

      "concurrent" ->
        IO.puts("\n#{name} / Concurrent · 3 tasks · 1 guest per task · 2 calls per guest")

        with_clients(profile, 3, fn clients ->
          concurrent(clients, api)
        end)
    end

    IO.puts("PASS · results checked and guest cleanup confirmed")
  end

  defp both({deployment, _, channel} = profile, api, name) do
    with_clients({deployment, :linked, channel}, 1, fn [linked] ->
      with_clients(profile, 1, fn [independent] ->
        {:ok, html} = api.render(linked, "# One")
        {:ok, ^html} = api.render(independent, "# One")
        true = String.contains?(html, "<h1>One</h1>")
        IO.puts("#{name} · same VM, both providers checked")
      end)
    end)
  end

  defp concurrent(clients, api) do
    tasks =
      for {ctx, title} <- Enum.zip(clients, ["Café", "東京", "Zürich"]) do
        Task.async(fn ->
          {:worker, id} = ctx.target.selector
          first = render(api, ctx, "## #{title}", "<h2>#{title}</h2>")
          second = render(api, ctx, "Visit *#{title}*.", "<p>Visit <em>#{title}</em>.</p>")
          {id, [first, second]}
        end)
      end

    tasks |> Task.await_many(15_000) |> show_calls()
  end

  defp deployment(settings, profile, lang, api) do
    case settings do
      %{"route" => "agent"} ->
        MarkdownCustody.resolve(settings, profile)

      _ ->
        {:ok, local} = SnakeBridge.Launch.profile("generated/releases", lang, api.digest())

        if settings, do: MarkdownCustody.resolve(settings, local), else: {local, :linked}
    end
  end

  defp render(api, ctx, markdown, expected) do
    start = System.monotonic_time(:microsecond)
    {:ok, html} = api.render(ctx, markdown)
    finish = System.monotonic_time(:microsecond)
    # pulldown-cmark terminates block elements with a newline.
    ^html = if api == RustMarkdown, do: expected <> "\n", else: expected
    {start, finish, "#{markdown} → #{String.trim_trailing(html)}"}
  end

  defp show_calls(guests) do
    calls = for {_, pair} <- guests, call <- pair, do: call
    zero = Enum.min(for {start, _, _} <- calls, do: start)
    time = fn t -> String.pad_leading(Integer.to_string(t - zero), 6) end

    IO.puts("  Guest    Call Start → End µs  Markdown → HTML")

    for {id, pair} <- guests, {{start, finish, result}, call} <- Enum.with_index(pair, 1) do
      IO.puts(
        "  #{String.pad_trailing(id, 8)}  #{call}  #{time.(start)} → #{time.(finish)}  #{result}"
      )
    end

    # Overlap can increase only when a call starts. A returned call is no longer in flight.
    peak =
      Enum.max(
        for {t, _, _} <- calls, do: Enum.count(calls, fn {a, b, _} -> a <= t and t < b end)
      )

    overlap =
      if peak > 1,
        do: "Peak overlap: #{peak} Elixir calls in flight",
        else: "No call overlap observed"

    IO.puts("  #{overlap} · each guest reused for call 2")
  end

  # Acquire every client before dispatch. Each successful start owns one stop,
  # even if the next startup or a result check fails.
  defp with_clients(profile, count, run, contexts \\ [])
  defp with_clients(_, 0, run, contexts), do: run.(contexts)

  defp with_clients(profile, count, run, contexts) do
    {deployment, custody, channel} = profile
    id = "#{deployment.language}-#{count}"
    linked = custody == :linked

    opts =
      if linked,
        do: [custody: %{provider: Snakepit.Sub.Binding}],
        else: [custody: %{custody | record: Path.join(custody.record, id <> ".json")}]

    {:ok, pid} = Direct.start_link([id: id, profile: deployment, channel: channel] ++ opts)

    try do
      :ok = Direct.await_ready(pid, 10_000)
      {:ok, ctx} = Direct.context(pid)
      with_clients(profile, count - 1, run, [ctx | contexts])
    catch
      kind, reason ->
        cleanup = Direct.stop(pid)

        unless match?({:ok, %{cleanup: {:confirmed, _}}}, cleanup),
          do: IO.warn("cleanup after failure for #{id}: #{inspect(cleanup)}")

        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      value ->
        scope = if linked, do: SubCore.Channel.containment(), else: custody.containment

        {:ok, %{cleanup: {:confirmed, ^scope}, termination_reason: :natural, root_exit: exit}} =
          Direct.stop(pid)

        true = exit in [{:code, 0}, {:windows_code, 0}]
        value
    end
  end
end
