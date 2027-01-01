Code.require_file("../paths.exs", __DIR__)

defmodule Live do
  alias Snakepit.Core.Value.Bytes

  def profile(lang) do
    digest = if lang == "python", do: PyExample.digest(), else: RustExample.digest()
    {:ok, profile} = SnakeBridge.Launch.profile("generated/releases", lang, digest)
    profile
  end

  def start(lang, id) do
    profile = profile(lang)
    ready([custody: %{provider: Snakepit.Sub.Binding}, id: id, profile: profile], 10_000)
  end

  def ready(opts, timeout) do
    {:ok, pid} = SnakeBridge.Direct.start_link(FixtureInstallation.options(opts))

    try do
      :ok = SnakeBridge.Direct.await_ready(pid, timeout)
      {:ok, ctx} = SnakeBridge.Direct.context(pid)
      {pid, ctx}
    catch
      kind, reason ->
        SnakeBridge.Direct.stop(pid)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  def check("rust", ctx) do
    {:ok, 81} = RustExample.square(ctx, 9)

    for {left, right} <- [{<<0, 255>>, <<128, 42>>}, {"", "r"}, {"l", ""}] do
      expected = left <> "→" <> right

      {:ok, %Bytes{data: ^expected}} =
        RustExample.join(ctx, %Bytes{data: left}, "→", %Bytes{data: right})
    end

    %{value: "00ff"} = RustExample.encode_outcome(ctx, %Bytes{data: <<0, 255>>})
    %{value: [1, 2, 3]} = RustExample.order_outcome(ctx, [3, 1, 2])

    %{status: :completed, error: %{code: "foreign_error", message: "overflow"}} =
      RustExample.square_outcome(ctx, 1_099_511_627_776)

    {:ok, 4} = RustExample.square(ctx, 2)

    for size <- [65_536, 1_048_576] do
      data = :binary.copy(<<0>>, size)
      {:ok, %Bytes{data: result}} = RustExample.invert(ctx, %Bytes{data: data})
      true = result == :binary.copy(<<255>>, size)
    end
  end

  def check("python", ctx) do
    {:ok, 3.0} = PyExample.sqrt(ctx, 9)

    trace = %Snakepit.Core.Trace{
      trace_id: String.duplicate("1", 32),
      span_id: String.duplicate("2", 16),
      parent_span_id: String.duplicate("3", 16),
      metadata: %{"label" => "text", "n" => 1, "flag" => true}
    }

    %{status: :completed, value: 120, trace: child} =
      PyExample.factorial_outcome(%{ctx | trace: trace}, 5)

    true = child.trace_id == trace.trace_id and child.parent_span_id == trace.span_id
    true = child.metadata == trace.metadata and child.span_id != trace.span_id
    invalid = %{trace | metadata: %{"binary" => %Bytes{data: "tail"}}}

    {:error, %SnakeBridge.Error{status: :rejected}} =
      PyExample.factorial(%{ctx | trace: invalid}, 5)

    %{value: [1, 2, 3]} = PyExample.sort_outcome(ctx, [3, 1, 2])
    failed = PyExample.sqrt_outcome(ctx, -1)

    %{
      status: :completed,
      error: %{
        code: "foreign_error",
        message: "math domain error",
        details: %{"type" => "ValueError"}
      }
    } = failed

    {:error,
     %SnakeBridge.Error{
       status: :completed,
       kind: :foreign_error,
       message: "math domain error",
       request_id: request,
       attempt_id: attempt
     }} = SnakeBridge.Result.project(failed)

    true = request == failed.request_id and attempt == failed.attempt_id
    {:ok, 2.0} = PyExample.sqrt(ctx, 4)
    for size <- [65_536, 1_048_576] do
      data = :binary.copy(<<17>>, size)
      {:ok, %Bytes{data: result}} = PyExample.compress(ctx, %Bytes{data: data})
      ^data = :zlib.uncompress(result)
    end
  end

  def resources(lang, ctx) do
    api = if lang == "rust", do: RustExample, else: PyExample
    {:ok, scope} = SnakeBridge.Runtime.open_scope(ctx, "owner")
    scoped = %{ctx | scope: scope, result_policy: :ref}

    %{status: :completed, value: %Snakepit.Core.Handle{} = h} =
      api.retain_outcome(scoped, %Bytes{data: "abc"})

    %{status: :rejected} = Task.async(fn -> api.size_outcome(scoped, h) end) |> Task.await()
    %{status: :rejected} = api.size_outcome(scoped, %{h | domain_epoch: "other"})
    %{value: 3} = api.size_outcome(scoped, h)
    %{status: :completed, error: nil} = SnakeBridge.Runtime.release(scoped, h)
    %{status: :rejected} = api.size_outcome(scoped, h)
    %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(scoped)
    %{status: :rejected} = api.retain_outcome(scoped, %Bytes{data: "abc"})
  end
end
