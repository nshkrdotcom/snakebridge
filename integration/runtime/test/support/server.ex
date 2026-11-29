defmodule SnakeBridge.RuntimeFixture.Server do
  @moduledoc false
  use GenServer
  @fixtures Path.expand("../../fixtures", __DIR__)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  def child_spec(opts),
    do: %{
      id: Keyword.fetch!(opts, :id),
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }

  def ready(server), do: GenServer.call(server, :ready, 15_000)
  def stop(server), do: GenServer.call(server, :stop, 5_000)

  def guest(id, token_file, extra \\ []) do
    [
      id: id,
      args:
        [
          "-m",
          "snakebridge_channel",
          "--listen",
          "127.0.0.1:0",
          "--worker-id",
          id,
          "--token-file",
          token_file,
          "--insecure-loopback"
        ] ++ extra
    ]
  end

  def proxy(upstream, control),
    do: [
      id: {:proxy, control},
      args: [Path.join(@fixtures, "tcp_proxy.py"), "--upstream", upstream, "--control", control]
    ]

  @impl true
  def init(opts) do
    python =
      System.find_executable("python3") ||
        raise "Python 3 is required for the grpc acceptance gate"

    manager = Path.join(@fixtures, "managed_process.py")
    args = [manager, python, "-u"] ++ Keyword.fetch!(opts, :args)
    # Resolve the applications owning the actual loaded modules. A detached
    # welded consumer therefore uses only installed :snakebridge assets.
    {:ok, application_paths} = SnakeBridge.Guest.python_paths()
    paths = Enum.join(application_paths ++ [@fixtures], ":")

    port =
      Port.open(
        {:spawn_executable, String.to_charlist(python)},
        [
          :binary,
          :exit_status,
          :use_stdio,
          :stderr_to_stdout,
          args: Enum.map(args, &String.to_charlist/1),
          env: [{~c"PYTHONPATH", String.to_charlist(paths)}]
        ]
      )

    {:ok, %{port: port, buffer: "", ready: nil, waiters: [], stop_waiters: []}}
  end

  @impl true
  def handle_call(:ready, from, %{ready: nil} = state),
    do: {:noreply, %{state | waiters: [from | state.waiters]}}

  def handle_call(:ready, _from, state), do: {:reply, state.ready, state}

  def handle_call(:stop, from, state) do
    Port.command(state.port, "stop\n")
    {:noreply, %{state | stop_waiters: [from | state.stop_waiters]}}
  end

  @impl true
  def handle_info({port, {:data, bytes}}, %{port: port} = state) do
    buffer = state.buffer <> bytes
    if byte_size(buffer) > 1_048_576, do: raise("fixture output limit")
    lines = String.split(buffer, "\n")
    {tail, complete} = List.pop_at(lines, -1)

    next =
      Enum.reduce(complete, %{state | buffer: tail}, fn line, acc ->
        case Jason.decode(line) do
          {:ok, %{"event" => "ready"} = ready} ->
            Enum.each(acc.waiters, &GenServer.reply(&1, ready))
            %{acc | ready: ready, waiters: []}

          _ ->
            acc
        end
      end)

    {:noreply, next}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    Enum.each(state.stop_waiters, &GenServer.reply(&1, :ok))

    if state.stop_waiters == [],
      do: {:stop, {:fixture_exited, status}, state},
      else: {:stop, :normal, %{state | port: nil}}
  end

  @impl true
  def terminate(_, %{port: nil}), do: :ok

  def terminate(_, state) do
    try do
      Port.command(state.port, "stop\n")
      Port.close(state.port)
    rescue
      ArgumentError -> :ok
    end

    :ok
  end
end
