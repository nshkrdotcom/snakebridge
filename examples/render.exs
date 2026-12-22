defmodule Render do
  alias SnakeBridge.Direct

  def run(lang, sample) do
    {api, exe} =
      case lang do
        "python" -> {PythonMarkdown, ".venv/bin/python"}
        "rust" -> {RustMarkdown, "_build/native/release/markdown-guest"}
      end

    profile = %{
      language: lang,
      executable: Path.expand(exe),
      artifact: Base.encode16(:crypto.hash(:sha256, File.read!(exe)), case: :lower),
      exports: Path.expand("generated/#{lang}.json"),
      digest: api.digest()
    }

    IO.puts("\n#{lang} / #{sample}")

    case sample do
      "basic" ->
        with_clients(profile, 1, fn [ctx] ->
          render(api, ctx, "# Hello, **Elixir**!", "<h1>Hello, <strong>Elixir</strong>!</h1>")
        end)

      "concurrent" ->
        with_clients(profile, 3, fn clients ->
          tasks =
            for {ctx, title} <- Enum.zip(clients, ["Café", "東京", "Zürich"]) do
              Task.async(fn ->
                render(api, ctx, "## #{title}", "<h2>#{title}</h2>")
                render(api, ctx, "Visit *#{title}*.", "<p>Visit <em>#{title}</em>.</p>")
              end)
            end

          Task.await_many(tasks, 15_000)
        end)
    end

    IO.puts("PASS · results checked and guest cleanup confirmed")
  end

  defp render(api, ctx, markdown, expected) do
    %{status: :completed, error: nil, value: html} = api.render(ctx, [markdown], %{})
    # pulldown-cmark terminates block elements with a newline.
    ^html = if api == RustMarkdown, do: expected <> "\n", else: expected
    IO.puts("  #{inspect(markdown)} → #{String.trim_trailing(html)}")
  end

  # Acquire every client before dispatch. Each successful start owns one stop,
  # even if the next startup or a result check fails.
  defp with_clients(profile, count, run, contexts \\ [])
  defp with_clients(_, 0, run, contexts), do: run.(contexts)

  defp with_clients(profile, count, run, contexts) do
    {:ok, pid} = Direct.start_link(id: "#{profile.language}-#{count}", profile: profile)

    try do
      :ok = Direct.await_ready(pid, 10_000)
      {:ok, ctx} = Direct.context(pid)
      with_clients(profile, count - 1, run, [ctx | contexts])
    after
      {:ok, %{cleanup: {:confirmed, :group}}} = Direct.stop(pid)
    end
  end
end

[_ | _] = cases = System.argv()
Enum.each(Enum.chunk_every(cases, 2), fn [lang, sample] -> Render.run(lang, sample) end)
