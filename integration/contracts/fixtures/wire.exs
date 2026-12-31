defmodule WireTrial do
  @moduledoc false
  alias Snakepit.Core.Value.Bytes

  # Trace the warmed SP3 subject across its physically separate control/data
  # owners. Measurements are observations of this serial sample, not timing
  # proofs or authorization to merge a control receipt into data traffic.
  def run(lang, pid, ctx) do
    %{custody: %{original_handle: original}} = :sys.get_state(pid)
    subject = SubCore.Wire.Frame.subject(original)
    api = if lang == "python", do: PyExample, else: RustExample
    native = if original.mode in [:local_direct, :remote_direct], do: Sub, else: SubInd
    registry = if native == Sub, do: Sub.Runtime.Registry, else: SubInd.Runtime.Registry
    key = {original.host, original.mode, original.namespace, original.incarnation, original.id}
    [{session, _}] = Registry.lookup(registry, key)
    control = Map.get(:sys.get_state(session), :worker, session)
    %{data: %{actor: data, ready?: true}} = :sys.get_state(control)
    true = is_pid(control) and is_pid(data) and control != data
    trace = :trace.session_create(:serial_wire, self(), [])

    try do
      # The actual original Session names both physical owners. No unrelated
      # process or application payload is retained in this diagnostic report.
      for owner <- [control, data], do: :trace.process(trace, owner, true, [:call, :monotonic_timestamp])
      1 = :trace.function(trace, {SubCore.Wire, :encode, 6}, [{:_, [], [{:return_trace}]}], [:local])
      1 = :trace.function(trace, {SubCore.Wire, :decode, 1}, true, [:local])

      for size <- [0, 65_536, 1_048_576, :stderr] do
        bytes = if is_integer(size), do: :binary.copy(<<17>>, size)
        {elapsed, _} = :timer.tc(fn ->
          {:ok, status} = apply(native, :status, [original])
          true = status.freshness == :authoritative
          sample(size, lang, ctx, api, bytes)
        end)
        pending = MapSet.new(for owner <- [control, data], do: {owner, :trace.delivered(trace, owner)})
        {sent, received} = collect(pending, subject, [], [])
        true = sent != [] and received != []
        lanes = for role <- [:control, :data], into: %{} do
          tx = Enum.filter(sent, &(&1.role == role))
          rx = Enum.filter(received, &(&1.role == role))
          true = tx != [] and rx != []
          for {_, stream} <- Enum.group_by(tx, &{&1.owner, &1.epoch, &1.generation}) do
            true = Enum.all?(Enum.chunk_every(stream, 2, 1, :discard), fn [a,b] -> a.request < b.request end)
          end
          {to_string(role), %{tx: length(tx), rx: length(rx),
            tx_bytes: Enum.sum_by(tx, & &1.bytes), rx_bytes: Enum.sum_by(rx, & &1.bytes),
            generations: Enum.map(tx ++ rx, & &1.generation) |> Enum.uniq() |> Enum.sort(),
            requests: Enum.frequencies_by(tx, & &1.kind)}}
        end
        control_owners = sent |> Enum.filter(&(&1.role == :control)) |> Enum.map(& &1.owner) |> MapSet.new()
        data_owners = sent |> Enum.filter(&(&1.role == :data)) |> Enum.map(& &1.owner) |> MapSet.new()
        true = MapSet.disjoint?(control_owners, data_owners)
        IO.puts(JSON.encode!(%{wire: lang, protocol: "SP3", sample: size, wall_us: elapsed,
          physical_owners_distinct: true, lanes: lanes}))
      end
    after
      :trace.session_destroy(trace)
    end
  end

  defp sample(0, lang, ctx, _api, _bytes) do
    if lang == "python" do
      for _ <- 1..20, do: {:ok, 3.0} = PyExample.sqrt(ctx, 9)
    else
      for _ <- 1..20, do: {:ok, 81} = RustExample.square(ctx, 9)
    end
  end

  defp sample(:stderr, _lang, ctx, api, _bytes) do
    %{status: :completed, error: nil} = api.pressure_outcome(ctx, 2_097_152)
  end

  defp sample(size, lang, ctx, _api, bytes) do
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

  defp collect(pending, subject, sent, received) when length(sent) + length(received) <= 16_384 do
    receive do
      {:trace_ts, owner, :return_from, {SubCore.Wire, :encode, 6}, {:ok, packet}, _} ->
        collect(pending, subject, record(owner, packet, subject, sent), received)
      {:trace_ts, owner, :call, {SubCore.Wire, :decode, [packet]}, _} ->
        collect(pending, subject, sent, record(owner, packet, subject, received))
      {:trace_ts, _, :call, {SubCore.Wire, :encode, _}, _} ->
        collect(pending, subject, sent, received)
      {:trace_ts, _, :return_from, {SubCore.Wire, :encode, 6}, _, _} ->
        collect(pending, subject, sent, received)
      {:trace_delivered, owner, ref} ->
        true = MapSet.member?(pending, {owner, ref})
        pending = MapSet.delete(pending, {owner, ref})
        if MapSet.size(pending) == 0, do: {Enum.reverse(sent), Enum.reverse(received)},
          else: collect(pending, subject, sent, received)
    after
      5000 -> raise "missing physical wire trace barrier"
    end
  end
  defp collect(_, _, _, _), do: raise("bounded wire observation exceeded")

  defp record(owner, packet, selected, records) do
    case SubCore.Wire.decode(packet) do
      {:ok, %{subject: subject} = frame} ->
        if Map.take(subject, [:namespace, :id, :incarnation]) == Map.take(selected, [:namespace, :id, :incarnation]) do
          [%{owner: owner, kind: frame.kind, epoch: frame.epoch, request: frame.request,
            role: subject.role, generation: subject.generation, bytes: byte_size(packet)} | records]
        else
          records
        end
      _ -> records
    end
  end
end
