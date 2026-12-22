Code.require_file("paths.exs", __DIR__)

if Application.get_env(:markdown_examples, :custody),
  do: Code.require_file("custody.exs", __DIR__)

defmodule Render do
  @compile {:no_warn_undefined, MarkdownCustody}
  alias SnakeBridge.Direct

  def run(lang, sample) do
    {api, exe} =
      case lang do
        "python" -> {PythonMarkdown, MarkdownPaths.python()}
        "rust" -> {RustMarkdown, MarkdownPaths.binary("release/markdown-guest")}
      end

    profile = %{
      language: lang,
      exports: Path.expand("generated/#{lang}.json"),
      digest: api.digest()
    }

    settings = Application.get_env(:markdown_examples, :custody)

    profile =
      case settings do
        %{"route" => "agent", "host" => host} ->
          IO.puts("Independent on #{host}")
          MarkdownCustody.resolve(settings, profile)

        _ ->
          local =
            Map.merge(profile, %{
              executable: Path.expand(exe),
              artifact: SnakeBridge.Launch.artifact!(lang, exe)
            })

          if settings, do: MarkdownCustody.resolve(settings, local), else: {local, :linked}
      end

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
    {deployment, custody} = profile
    id = "#{deployment.language}-#{count}"
    linked = custody == :linked

    opts =
      if linked,
        do: [],
        else: [custody: %{custody | record: Path.join(custody.record, id <> ".json")}]

    {:ok, pid} = Direct.start_link([id: id, profile: deployment] ++ opts)

    :ok = Direct.await_ready(pid, 10_000)

    try do
      {:ok, ctx} = Direct.context(pid)
      with_clients(profile, count - 1, run, [ctx | contexts])
    after
      scope = if linked, do: Snakepit.Sub.Binding.containment(), else: custody.containment
      {:ok, %{cleanup: {:confirmed, ^scope}}} = Direct.stop(pid)
    end
  end
end

[_ | _] = cases = System.argv()
Enum.each(Enum.chunk_every(cases, 2), fn [lang, sample] -> Render.run(lang, sample) end)
