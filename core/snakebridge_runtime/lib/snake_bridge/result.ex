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
  alias SnakeBridge.Error
  alias Snakepit.Core.{Authority, Outcome}

  @type t(value) :: {:ok, value} | {:error, Error.t()}
  @spec project(Outcome.t()) :: t(Snakepit.Core.Value.t())
  def project(receipt) do
    case Outcome.validate(receipt) do
      :ok -> assessed(receipt)
      _ -> malformed()
    end
  rescue
    KeyError -> malformed()
    FunctionClauseError -> malformed()
  end

  defp malformed do
    {:error,
     %Error{
       status: :unknown,
       kind: :uncertain,
       code: :invalid_settlement,
       message: "Invalid settlement",
       details: %{},
       delivery: :unknown,
       result_validity: :unchecked,
       resource_safety: :quarantine
     }}
  end

  defp assessed(%Outcome{status: :completed, result_validity: :valid, error: nil} = o) do
    if o.resource_safety == :quarantine and Authority.contains_handle?(o.value),
      do: failure(o, :resource_unavailable),
      else: {:ok, o.value}
  end

  defp assessed(%Outcome{} = o),
    do: failure(o, if(o.error, do: o.error.code, else: :missing_assessment))

  defp failure(o, code) do
    kind =
      failure_kind(o, code)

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

  defp failure_kind(o, code) do
    cond do
      o.status == :unknown -> :uncertain
      o.status == :rejected -> :rejected
      code == :missing_assessment -> :missing_assessment
      o.result_validity == :invalid -> :invalid_result
      code == :resource_unavailable -> :resource_unavailable
      o.status == :completed and not is_nil(o.error) -> :foreign_error
      true -> :delivery
    end
  end
end
