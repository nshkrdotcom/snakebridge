defmodule WireTrial do
  @moduledoc false
  alias Snakepit.Core.Value.Bytes

  # Trace one warmed SP2 connection. The reduction is an upper bound from
  # successful serial traffic, never a promise about a different peer.
  def run(lang, pid, ctx) do
    {:monitors, [{:process, session}]} = Process.info(pid, :monitors)
    io = Map.get(:sys.get_state(session), :worker, session)
    api = if lang == "python", do: PyExample, else: RustExample
    trace = :trace.session_create(:serial_wire, self(), [])

    try do
      :trace.process(trace, io, true, [:call, :monotonic_timestamp])

      1 =
        :trace.function(trace, {SubCore.Wire, :encode, 5}, [{:_, [], [{:return_trace}]}], [:local])

      1 = :trace.function(trace, {SubCore.Wire, :decode, 1}, true, [:local])

      for size <- [0, 65_536, 1_048_576, :stderr] do
        bytes = if is_integer(size), do: :binary.copy(<<17>>, size)

        {elapsed, _} =
          :timer.tc(fn ->
            case size do
              0 ->
                for _ <- 1..20 do
                  if lang == "python",
                    do: {:ok, 3.0} = PyExample.sqrt(ctx, 9),
                    else: {:ok, 81} = RustExample.square(ctx, 9)
                end

              :stderr ->
                %{status: :completed, error: nil} = api.pressure_outcome(ctx, 2_097_152)

              _ ->
                if lang == "python" do
                  %{value: %Bytes{data: got}} =
                    PyExample.compress_outcome(ctx, %Bytes{data: bytes})

                  ^bytes = :zlib.uncompress(got)
                else
                  %{value: %Bytes{data: got}} =
                    RustExample.invert_outcome(ctx, %Bytes{data: bytes})

                  true = got == :binary.copy(<<238>>, size)
                end
            end
          end)

        ref = :trace.delivered(trace, io)
        {frames, inbound, bytes_in} = collect(ref, [], 0, 0)
        true = inbound > 0 and frames != []
        kinds = Enum.frequencies_by(frames, &elem(&1, 0))
        # An event receipt can ride only an immediately following request
        # in the same epoch, never a control or another receipt.
        # Trace timestamps are nanoseconds even when the VM native unit differs.
        merges =
          Enum.count(Enum.chunk_every(frames, 2, 1, :discard), fn
            [{:event_ack, e, a, _}, {kind, e, b, _}]
            when kind in [:credit, :ack, :write, :op_status] ->
              (b - a) in 0..1_000_000

            _ ->
              false
          end)

        IO.puts(
          JSON.encode!(%{
            wire: lang,
            sample: size,
            wall_us: elapsed,
            tx: length(frames),
            rx: inbound,
            tx_bytes: Enum.sum_by(frames, &elem(&1, 3)),
            rx_bytes: bytes_in,
            requests: kinds,
            adjacent_receipts: merges
          })
        )
      end
    after
      :trace.session_destroy(trace)
    end
  end

  defp collect(ref, frames, n, bytes) do
    receive do
      {:trace_ts, _, :return_from, {SubCore.Wire, :encode, 5}, {:ok, packet}, ts} ->
        {:ok, %{kind: kind, epoch: epoch}} = SubCore.Wire.decode(packet)
        collect(ref, [{kind, epoch, ts, byte_size(packet)} | frames], n, bytes)

      {:trace_ts, _, :call, {SubCore.Wire, :decode, [packet]}, _} ->
        collect(ref, frames, n + 1, bytes + byte_size(packet))

      {:trace_ts, _, :call, {SubCore.Wire, :encode, _}, _} ->
        collect(ref, frames, n, bytes)

      {:trace_delivered, _, ^ref} ->
        {Enum.reverse(frames), n, bytes}
    after
      5000 -> raise "missing wire trace barrier"
    end
  end
end
