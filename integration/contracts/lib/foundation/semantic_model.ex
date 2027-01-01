defmodule SnakeBridge.Foundation.SemanticModel do
  @moduledoc "Independent finite expected-state model for real linked foreign histories."
  # No production converter, Guest state machine, reflection hook or codec is
  # imported. These are symbolic model identities, never live tokens.
  def run(language, actions) when language in ~w(python rust) and length(actions) in 1..20 do
    true = hd(actions)["kind"] == "retain"

    {observations, state} =
      Enum.map_reduce(actions, %{objects: %{}, aliases: [], next: 0}, fn action, state ->
        {next, observation} = step(language, state, action)
        {observation, next}
      end)

    %{
      "schema" => "snakebridge.semantic.observation/1",
      "language" => language,
      "observations" => observations,
      "live_before_close" => map_size(state.objects),
      "live_after_close" => 0,
      "cleanup" => "complete"
    }
  end

  defp step(_language, state, %{"kind" => "sort", "values" => values}) do
    true =
      is_list(values) and length(values) <= 32 and
        Enum.all?(values, &(is_integer(&1) and &1 in -100_000..100_000))

    {state, completed(Enum.sort(values))}
  end

  defp step(language, state, %{"kind" => "error"}) do
    message = if language == "python", do: "math domain error", else: "overflow"

    {state,
     %{
       "status" => "completed",
       "value" => nil,
       "error" => %{"code" => "foreign_error", "message" => message}
     }}
  end

  defp step(language, state, %{"kind" => "retain", "bytes_hex" => hex}) do
    bytes = Base.decode16!(hex, case: :lower)
    true = byte_size(bytes) <= 64 and state.next < 32

    contents =
      if language == "rust",
        do: bytes |> :binary.bin_to_list() |> Enum.reverse() |> :binary.list_to_bin(),
        else: bytes

    id = state.next

    {%{
       state
       | objects: Map.put(state.objects, id, contents),
         aliases: state.aliases ++ [id],
         next: id + 1
     }, completed(%{"handle_kind" => "buffer"})}
  end

  defp step(_language, state, %{"kind" => "alias", "index" => index}) do
    id = Enum.fetch!(state.aliases, rem(index, length(state.aliases)))
    {%{state | aliases: state.aliases ++ [id]}, completed(%{"alias" => id})}
  end

  defp step(_language, state, %{"kind" => kind, "index" => index})
       when kind in ~w(size release stale) do
    id = Enum.fetch!(state.aliases, rem(index, length(state.aliases)))

    case {kind, Map.fetch(state.objects, id)} do
      {"stale", _} -> {state, rejected()}
      {_, :error} -> {state, rejected()}
      {"size", {:ok, bytes}} -> {state, completed(byte_size(bytes))}
      {"release", {:ok, _}} -> {%{state | objects: Map.delete(state.objects, id)}, completed(nil)}
    end
  end

  defp completed(value), do: %{"status" => "completed", "value" => value, "error" => nil}

  defp rejected,
    do: %{"status" => "rejected", "value" => nil, "error" => %{"code" => "stale_handle"}}
end
