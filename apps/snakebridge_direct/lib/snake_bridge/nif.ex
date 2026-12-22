defmodule SnakeBridge.Rust.NIF do
  @moduledoc """
  Reserved executor backend for explicitly reviewed Rust exports. No launch,
  remote handles or fallback. Loading a NIF requires a separate runtime build
  with scheduler and resource policy, even for an approved process release.
  """
  @behaviour Snakepit.Core.Executor
  def prepare(_, _), do: Snakepit.Core.Error.deferred("rust.nif")
  @impl true
  def invoke(_, request, _), do: Snakepit.Core.Outcome.rejected(request, :not_implemented)
end
