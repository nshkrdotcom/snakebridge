Code.require_file("../paths.exs", __DIR__)

defmodule Live do
  alias Snakepit.Core.Value.Bytes

  def profile(lang) do
    {exe, digest} =
      case lang do
        "python" -> {ContractPaths.python(), PyExample.digest()}
        "rust" -> {ContractPaths.guest(), RustExample.digest()}
      end

    %{
      language: lang,
      artifact: File.read!("generated/" <> lang <> ".sha256"),
      executable: Path.expand(exe),
      exports: Path.expand("generated/" <> lang <> ".json"),
      digest: digest
    }
  end

  def start(lang, id) do
    profile = profile(lang)
    {:ok, pid} = SnakeBridge.Direct.start_link(id: id, profile: profile)
    :ok = SnakeBridge.Direct.await_ready(pid, 10000)
    {:ok, ctx} = SnakeBridge.Direct.context(pid)
    {pid, ctx}
  end

  def check("rust", ctx) do
    %{value: 81} = RustExample.square(ctx, [9], %{})
    %{value: "00ff"} = RustExample.encode(ctx, [%Bytes{data: <<0, 255>>}], %{})
    %{value: [1, 2, 3]} = RustExample.order(ctx, [[3, 1, 2]], %{})

    %{status: :completed, error: %{code: "foreign_error"}} =
      RustExample.square(ctx, [1_099_511_627_776], %{})

    data = :binary.copy(<<0>>, 1_048_576)
    %{value: %Bytes{data: result}} = RustExample.invert(ctx, [%Bytes{data: data}], %{})
    true = result == :binary.copy(<<255>>, 1_048_576)
  end

  def check("python", ctx) do
    %{value: 3.0} = PyExample.sqrt(ctx, [9], %{})
    %{value: 120} = PyExample.factorial(ctx, [5], %{})
    %{value: [1, 2, 3]} = PyExample.sort(ctx, [[3, 1, 2]], %{})
    %{status: :completed, error: %{code: "foreign_error"}} = PyExample.sqrt(ctx, [-1], %{})
    data = :binary.copy(:crypto.strong_rand_bytes(1024), 1024)
    %{value: %Bytes{data: result}} = PyExample.compress(ctx, [%Bytes{data: data}], %{})
    ^data = :zlib.uncompress(result)
  end

  def resources(lang, ctx) do
    api = if lang == "rust", do: RustExample, else: PyExample
    {:ok, scope} = SnakeBridge.Runtime.open_scope(ctx, "owner")
    scoped = %{ctx | scope: scope, result_policy: :ref}

    %{status: :completed, value: %Snakepit.Core.Handle{} = h} =
      api.retain(scoped, [%Bytes{data: "abc"}], %{})

    %{status: :rejected} = Task.async(fn -> api.size(scoped, [h], %{}) end) |> Task.await()
    %{status: :rejected} = api.size(scoped, [%{h | domain_epoch: "other"}], %{})
    %{value: 3} = api.size(scoped, [h], %{})
    %{status: :completed, error: nil} = SnakeBridge.Runtime.release(scoped, h)
    %{status: :rejected} = api.size(scoped, [h], %{})
    %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(scoped)
    %{status: :rejected} = api.retain(scoped, [%Bytes{data: "abc"}], %{})
  end
end
