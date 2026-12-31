defmodule ContractStartReplyCut do
  @moduledoc false

  def lose(handle, anchor, raw, deadline) do
    [{actor, {^handle, _, ^anchor}}] = Registry.lookup(SubInd.Runtime.Registry, SubInd.Contract.Handle.key(handle))
    worker = :sys.get_state(actor).worker
    observer = self()
    token = make_ref()
    :persistent_term.put({SubInd.Transport, worker}, fn conn, kind, original_end ->
      if kind == :start, do: park(conn, observer, token, min(deadline, original_end))
    end)
    caller = Task.async(fn -> SubInd.start(handle, raw, timeout: max(1, deadline - now())) end)
    try do
      receive do
        {:start_reply_held, ^token, ^worker, frame, digest} ->
          # Only the fixture saw the correlated success. The actual public
          # caller loses it. Production Connection handled DATA_OFFER and its
          # reserve/register/activate sequence before this terminal cut.
          %{"status" => "ok", "result" => %{"startup_operation" => operation}} = frame.payload
          true = operation == hex(anchor.operation_id)
          send(worker, {:discard_start_reply, token})
          {:error, %SubCore.Contract.Error{code: :outcome_unknown, retry: :reconcile}} = Task.await(caller, 5000)
          %{request: frame.request, epoch: frame.epoch, reply_sha256: digest}
      after
        max(0, deadline - now()) -> raise "actual START reply-loss barrier missing"
      end
    after
      :persistent_term.erase({SubInd.Transport, worker})
      send(worker, {:discard_start_reply, token})
    end
  end

  defp park(conn, observer, token, deadline) do
    worker = self()
    # A distinct observer wakes on actual delivery, leaving the original frame
    # in the Connection mailbox. No polling or alternate transport is used.
    task = Task.async(fn ->
      trace = :trace.session_create(:bridge_start_cut, self(), [])
      try do
        1 = :trace.process(trace, worker, true, [:receive])
        queued(worker, conn, deadline)
      after
        :trace.session_destroy(trace)
      end
    end)
    case Task.await(task, max(1, deadline - now())) do
      :progress -> :ok
      {frame, bytes} ->
        send(observer, {:start_reply_held, token, worker, frame, hex(:crypto.hash(:sha256, bytes))})
        receive do
          {:discard_start_reply, ^token} ->
            port = conn.port
            receive do
              {:ssl, ^port, ^bytes} -> :ok
            after
              0 -> raise "original correlated START frame disappeared"
            end
            :ok = SubInd.Transport.close(conn)
            # The original owner exits after closing its actual socket. The
            # Session receives its real monitor DOWN; no synthetic ssl_closed
            # notification stands in for a transport or process observation.
            exit(:shutdown)
        after
          max(0, deadline - now()) -> raise "START reply cut expired"
        end
    end
  end

  defp queued(worker, conn, deadline) do
    port = conn.port
    {:messages, messages} = Process.info(worker, :messages)
    bytes = Enum.find_value(messages, fn {:ssl, ^port, bytes} -> bytes; _ -> nil end)
    if bytes do
      {:ok, frame} = SubCore.Wire.decode(bytes)
      true = frame.epoch == conn.epoch and frame.subject == conn.subject
      case frame do
        %{kind: :event, request: 0} -> :progress
        %{kind: :data_offer} ->
          {:progress, _, _} = SubCore.Wire.response(conn, :start, frame)
          :progress
        %{kind: :reply} ->
          {:ok, _, _, _} = SubCore.Wire.response(conn, :start, frame)
          {frame, bytes}
      end
    else
      receive do
        {:trace, ^worker, :receive, _} -> queued(worker, conn, deadline)
      after
        max(0, deadline - now()) -> raise "native START delivery not observed"
      end
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
  defp hex(bytes), do: Base.encode16(bytes, case: :lower)
end
