defmodule SnakeBridge.Foundation.ReflectionModel do
  @moduledoc "Independent bounded model of Python values, ordered kwargs, aliases and cursor retirement."
  def run(actions) do
    true =
      length(actions) in 2..20 and Enum.map(Enum.take(actions, 2), & &1["kind"]) == ~w(box cursor)

    {observations, state} =
      Enum.map_reduce(
        actions,
        %{
          live: %{},
          boxes: [],
          cursors: [],
          next: 0,
          created_boxes: 0,
          created_cursors: 0,
          closed: 0
        },
        fn action, state ->
          {next, observation} = step(action, state)
          {observation, next}
        end
      )

    pending = Enum.count(state.live, fn {_, item} -> item.kind == "cursor" end)

    %{
      "schema" => "snakebridge.reflection.observation/1",
      "observations" => observations,
      "live_before_close" => map_size(state.live),
      "live_after_close" => 0,
      "native_stats_before" => [state.created_boxes, state.created_cursors, state.closed],
      "native_stats_after" => [state.created_boxes, state.created_cursors, state.closed + pending],
      "cleanup" => "complete"
    }
  end

  defp step(%{"kind" => kind, "values" => values}, state) when kind in ~w(box cursor) do
    true =
      is_list(values) and length(values) <= 16 and
        Enum.all?(values, &(is_integer(&1) and &1 in -100..100))

    id = state.next
    item = %{kind: kind, values: values, position: 0}
    next = %{state | next: id + 1, live: Map.put(state.live, id, item)}

    next =
      if kind == "box",
        do: %{next | boxes: next.boxes ++ [id], created_boxes: next.created_boxes + 1},
        else: %{next | cursors: next.cursors ++ [id], created_cursors: next.created_cursors + 1}

    {next, completed(%{"handle_kind" => if(kind == "box", do: "object", else: "iterator")})}
  end

  defp step(%{"kind" => "kwargs", "omit" => omit, "value" => value, "pairs" => pairs}, state) do
    true = is_boolean(omit) and is_list(pairs) and length(pairs) <= 8
    true = length(Enum.uniq_by(pairs, &hd/1)) == length(pairs)
    first = if omit, do: "omitted", else: normalize(value)

    kwargs =
      Enum.map(pairs, fn [key, v] -> %{"extension" => "tuple", "value" => [key, normalize(v)]} end)

    {state, completed([first, kwargs])}
  end

  defp step(%{"kind" => "rich", "name" => name}, state), do: {state, completed(rich(name))}

  defp step(%{"kind" => "error"}, state),
    do: {state, %{"status" => "completed", "error" => "python_exception", "value" => nil}}

  defp step(%{"kind" => kind, "index" => index} = action, state) do
    table = if kind in ~w(next close_cursor), do: state.cursors, else: state.boxes
    id = Enum.fetch!(table, rem(index, length(table)))

    cond do
      kind == "alias" ->
        {%{state | boxes: state.boxes ++ [id]}, completed(%{"alias" => id})}

      not Map.has_key?(state.live, id) or kind == "stale" ->
        {state, rejected()}

      kind == "append" ->
        item = state.live[id]
        next = put_in(state.live[id], %{item | values: item.values ++ [action["value"]]})
        {next, completed(nil)}

      kind == "attr" ->
        {state, completed(normalize(state.live[id].values))}

      kind == "release" ->
        {%{state | live: Map.delete(state.live, id)}, completed(nil)}

      kind == "close_cursor" ->
        {%{state | live: Map.delete(state.live, id), closed: state.closed + 1}, completed(nil)}

      kind == "next" ->
        item = state.live[id]

        if item.position < length(item.values) do
          next = put_in(state.live[id], %{item | position: item.position + 1})

          {next,
           completed(%{
             "state" => "item",
             "value" => normalize(Enum.at(item.values, item.position))
           })}
        else
          {%{state | live: Map.delete(state.live, id), closed: state.closed + 1},
           completed(%{"state" => "done", "value" => nil})}
        end

      true ->
        raise ArgumentError, "unknown bounded reflection action"
    end
  end

  defp normalize(value) when is_integer(value), do: %{"integer" => Integer.to_string(value)}
  defp normalize(value) when is_list(value), do: Enum.map(value, &normalize/1)
  defp normalize(value) when is_nil(value) or is_boolean(value) or is_binary(value), do: value
  defp rich("bigint"), do: normalize(Integer.pow(10, 90) + 7)
  defp rich("bytes"), do: %{"bytes_hex" => "00ff"}
  defp rich("tuple"), do: %{"extension" => "tuple", "value" => [normalize(3), nil]}

  defp rich("dict"),
    do: %{"extension" => "dict", "value" => [["z", normalize(1)], [normalize(7), "integer-key"]]}

  defp rich(name) when name in ~w(set frozenset),
    do: %{"extension" => name, "value" => [normalize(1), normalize(2)]}

  defp rich("nan"), do: %{"extension" => "float", "value" => "nan"}
  defp completed(value), do: %{"status" => "completed", "error" => nil, "value" => value}
  defp rejected, do: %{"status" => "rejected", "error" => "stale_handle", "value" => nil}
end
