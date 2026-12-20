defmodule SnakeBridge.Rust.NIF do
  @moduledoc """
  Reserved executor backend for explicitly reviewed Rust exports. No launch,
  remote handles or fallback. Loading a NIF requires a separate runtime build
  with scheduler and resource policy, even for an approved process release.
  """
  def start_link(_, _), do: Snakepit.Core.Error.deferred("rust.nif")
  def pin(_, _), do: Snakepit.Core.Error.deferred("rust.nif")
end
