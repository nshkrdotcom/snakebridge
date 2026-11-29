defmodule SnakeBridge.Env.Spec do
  @moduledoc "Portable environment intent. Local interpreter and files belong to resolution options."
  defstruct provider: :existing, python: nil, packages: [], lock_digest: nil, compatibility: %{}
end

defmodule SnakeBridge.Env.Evidence do
  @moduledoc "Portable observed facts and their provenance, not a compatibility verdict."
  defstruct facts: %{}, source: :observed
end

defmodule SnakeBridge.Env.Resolution do
  @moduledoc "Local resolved interpreter and explicit child-only overrides."
  @enforce_keys [:executable, :evidence]
  defstruct [:executable, :evidence, environment: []]
end

defmodule SnakeBridge.Env.Provider do
  @moduledoc "Preparation is explicit and may have effects. Resolution never installs."
  @callback resolve(struct(), keyword()) :: {:ok, struct()} | {:error, term()}
  @callback preparation_plan(struct(), keyword()) :: {:ok, list()} | {:error, term()}
end

defmodule SnakeBridge.Env do
  @moduledoc "Explicit Python environment resolution and preparation planning, independent of execution and compilation."
  alias SnakeBridge.Env.{Spec, Evidence, Resolution}
  def resolve(spec, opts \\ [])
  def resolve(%Spec{} = spec, opts) when is_list(opts) do
    with {:ok, provider} <- provider(spec.provider), do: provider.resolve(spec, opts)
  end
  def resolve(_, _), do: {:error, :invalid_environment_spec}
  def preparation_plan(%Spec{} = spec, opts \\ []) do
    with {:ok, provider} <- provider(spec.provider), do: provider.preparation_plan(spec, opts)
  end
  def provider(:existing), do: {:ok, SnakeBridge.Env.Providers.Existing}
  def provider(:uv), do: {:ok, SnakeBridge.Env.Providers.Uv}
  def provider(:venv), do: {:ok, SnakeBridge.Env.Providers.Venv}
  def provider(_), do: {:error, :unsupported_environment_provider}

  @doc "Resolve only an explicitly chosen interpreter; do not activate or install anything."
  def existing(python, opts) when is_binary(python) do
    executable = System.find_executable(python)
    environment = Keyword.get(opts, :environment, [])
    if is_binary(executable) and is_list(environment) and Enum.all?(environment, fn
      {key, value} when is_binary(key) and is_binary(value) -> key != "PYTHONPATH"
      _ -> false
    end) do
      {:ok, %Resolution{executable: Path.expand(executable), environment: environment,
        evidence: %Evidence{facts: Keyword.get(opts, :evidence, %{}), source: :operator_attested}}}
    else
      {:error, :interpreter_unavailable_or_invalid_environment}
    end
  end
  def existing(_, _), do: {:error, :invalid_interpreter}
end

defmodule SnakeBridge.Env.Compatibility do
  @moduledoc "Host policy approval is explicit, generation-specific and session-fenced. No observation fingerprint implies compatibility."
  def approve(generation, fence, evidence, policy) when is_function(policy, 3) do
    case policy.(generation, fence, evidence) do
      {:ok, claims} when is_map(claims) -> {:ok, %{generation: generation, fence: fence, claims: claims}}
      {:error, _} = error -> error
      _ -> {:error, :compatibility_not_established}
    end
  end
  @doc "Group explicitly approved worker fences for Context generation_approvals."
  def approvals(records) when is_list(records) do
    Enum.group_by(records, & &1.generation, & &1.fence)
  end
  def claims(%{generation: generation, fence: fence, claims: claims}, generation, fence), do: {:ok, claims}
  def claims(_, _, _), do: {:error, :stale_compatibility_approval}
end
