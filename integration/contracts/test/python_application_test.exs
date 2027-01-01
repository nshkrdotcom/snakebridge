Code.require_file(
  "../../../../snakepit/integration/contracts/lib/snakepit/qualification/certificates.ex",
  __DIR__
)

defmodule SnakeBridge.PythonApplicationTest do
  use ExUnit.Case, async: true
  alias Snakepit.Qualification.Certificates

  @moduletag :slow
  @script Path.expand("../fixtures/python/application_session.py", __DIR__)

  for name <- ~w(authenticated_session_is_one_use_and_same_session_calls_reuse_factory
                 failed_and_missing_authentication_cannot_import_the_installed_application
                 trusted_dynamic_tls_history_matches_independent_native_and_one_use) do
    test String.replace(name, "_", " ") do
      run_guest(unquote(name), [])
    end
  end

  test "an external effect survives result loss and only a new attempt repeats it" do
    history =
      for {key, idempotent} <- [{"non-idempotent", false}, {"business-idempotent", true}],
          attempt <- [:oracle, :lost, :successor] do
        key = if attempt == :oracle, do: "oracle-" <> key, else: key
        {"effect", key, idempotent}
      end

    run_guest(
      "external_effect_loss_has_no_terminal_result_and_new_attempt_has_application_semantics",
      history
    )
  end

  test "a held original finalizer cannot retire on controller loss or block its sibling" do
    run_guest(
      "known_copied_result_survives_held_failed_finalizer_and_independent_sibling_progress",
      [{"finalizer", "observed-cleanup", false}, {"finalizer", "lost-controller", false}]
    )
  end

  defp run_guest(name, history) do
    Certificates.with_python!(fn root ->
      listener =
        if history != [] do
          {:ok, socket} =
            :gen_tcp.listen(0, [
              :binary,
              ip: {127, 0, 0, 1},
              packet: 4,
              packet_size: 4096,
              active: false
            ])

          socket
        end

      {:ok, port} = if listener, do: :inet.port(listener), else: {:ok, 0}

      args = [
        "-I",
        "-B",
        "-u",
        @script,
        root,
        Integer.to_string(port),
        "InstalledAuthenticatedApplication.test_" <> name
      ]

      child =
        Port.open(
          {:spawn_executable, Path.expand(ContractPaths.python())},
          [:binary, :hide, :exit_status, :stderr_to_stdout, {:line, 4096}, args: args]
        )

      try do
        if listener, do: journal!(listener, child, Path.join(root, "effects"), history)
        finish(child, [])
      after
        if listener, do: :gen_tcp.close(listener)
        if Port.info(child), do: Port.close(child)
      end
    end)
  end

  # The controller owns the journal. No guest result can manufacture an observation.
  defp journal!(listener, child, path, history) do
    File.open!(path, [:exclusive, :write, :binary], fn file ->
      history
      |> Enum.with_index(1)
      |> Enum.reduce(%{}, fn {{kind, key, idempotent}, seq}, counts ->
        {:ok, peer} = :gen_tcp.accept(listener, 15_000)

        try do
          {:ok, packet} = :gen_tcp.recv(peer, 0, 10_000)
          hold = kind == "finalizer"

          assert JSON.decode!(packet) == %{
                   "kind" => kind,
                   "key" => key,
                   "idempotent" => idempotent,
                   "hold" => hold
                 }

          count = if idempotent, do: 1, else: Map.get(counts, key, 0) + 1
          receipt = JSON.encode!(%{kind: kind, key: key, request: seq, count: count})
          :ok = IO.binwrite(file, [receipt, "\n"])
          :ok = :file.sync(file)
          assert File.read!(path) |> String.split("\n", trim: true) |> Enum.at(seq - 1) == receipt

          if hold do
            true = Port.command(child, "entered\n")
            assert_receive {^child, {:data, {:eol, "release"}}}, 10_000
          end

          :ok = :gen_tcp.send(peer, receipt)
          Map.put(counts, key, count)
        after
          :gen_tcp.close(peer)
        end
      end)
    end)
  end

  defp finish(child, lines) do
    receive do
      {^child, {:data, {_, line}}} ->
        finish(child, [line | Enum.take(lines, 15)])

      {^child, {:exit_status, 0}} ->
        :ok

      {^child, {:exit_status, status}} ->
        flunk("Python application exited #{status}\n" <> Enum.join(Enum.reverse(lines), "\n"))
    after
      30_000 -> flunk("Python application did not exit")
    end
  end
end
