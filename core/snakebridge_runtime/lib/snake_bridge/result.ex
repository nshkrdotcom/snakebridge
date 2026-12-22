defmodule SnakeBridge.Error do
  @moduledoc "Failure evidence from one attempted operation. Unknown execution must never be replayed implicitly."
  defstruct [
    :status,
    :kind,
    :code,
    :message,
    :details,
    :request_id,
    :attempt_id,
    :trace,
    :worker,
    :result_validity,
    :resource_safety,
    :delivery
  ]

  @type t :: %__MODULE__{}
end

defmodule SnakeBridge.Result do
  @moduledoc "Project a correlated, assessed outcome locally without attempting another operation."
  alias Snakepit.Core.{Authority, Outcome}
  alias SnakeBridge.Error

  @type t(value) :: {:ok, value} | {:error, Error.t()}
  @spec project(Outcome.t()) :: t(Snakepit.Core.Value.t())
  def project(%Outcome{status: :completed, result_validity: :valid, error: nil} = o) do
    if o.resource_safety == :quarantine and Authority.contains_handle?(o.value),
      do: failure(o, :resource_unavailable),
      else: {:ok, o.value}
  end

  def project(%Outcome{} = o),
    do: failure(o, if(o.error, do: o.error.code, else: :missing_assessment))

  defp failure(o, code) do
    kind =
      cond do
        o.status == :unknown -> :uncertain
        o.status == :rejected -> :rejected
        o.result_validity == :invalid -> :invalid_result
        code in ["foreign_error", :foreign_error] -> :foreign_error
        true -> :delivery
      end

    {:error,
     %Error{
       status: o.status,
       kind: kind,
       code: code,
       message: if(o.error, do: o.error.message, else: "Unavailable result"),
       details: if(o.error, do: o.error.details, else: %{}),
       request_id: o.request_id,
       attempt_id: o.attempt_id,
       trace: o.trace,
       worker: o.worker,
       result_validity: o.result_validity,
       resource_safety: o.resource_safety,
       delivery: if(o.status == :unknown, do: :unknown, else: :withheld)
     }}
  end
end
