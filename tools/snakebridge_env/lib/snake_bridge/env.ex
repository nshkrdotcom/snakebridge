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
      {key, value} when is_binary(key) and is_binary(value) -> key not in ["PYTHONPATH", "PYTHONHOME", "PYTHONUSERBASE", "PYTHONSTARTUP"] and key != "" and not String.contains?(key, ["=", <<0>>]) and not String.contains?(value, <<0>>)
      _ -> false
    end) and length(Enum.uniq_by(environment, &elem(&1, 0))) == length(environment) do
      {:ok, %Resolution{executable: Path.expand(executable), environment: environment,
        evidence: %Evidence{facts: Keyword.get(opts, :evidence, %{}), source: :operator_attested}}}
    else
      {:error, :interpreter_unavailable_or_invalid_environment}
    end
  end
  def existing(_, _), do: {:error, :invalid_interpreter}

  if match?({:win32, _}, :os.type()) do
    # Pass the same venv identity as the Windows launcher directly to the interpreter.
    def guest(launcher) do
      config = Path.expand("../../pyvenv.cfg", launcher)

      with {:ok, text} <- File.read(config),
           [_, home] <- Regex.run(~r/^home = ([^\r\n]+)/m, text),
           :absolute <- Path.type(home) do
        existing(Path.join(home, "python.exe"), environment: [{"__PYVENV_LAUNCHER__", launcher}])
      else
        _ -> {:error, :invalid_environment_spec}
      end
    end
  else
    def guest(exe), do: existing(exe, [])
  end

  @doc "Validate an explicitly constructed local resolution without discovering an interpreter."
  def valid_resolution?(%Resolution{executable: executable, environment: environment, evidence: %Evidence{}}) do
    is_binary(executable) and Path.type(executable) == :absolute and is_list(environment) and
      Enum.all?(environment, fn
        {key, value} when is_binary(key) and is_binary(value) ->
          key not in ["PYTHONPATH", "PYTHONHOME", "PYTHONUSERBASE", "PYTHONSTARTUP"] and key != "" and
            not String.contains?(key, ["=", <<0>>]) and not String.contains?(value, <<0>>)
        _ -> false
      end) and length(Enum.uniq_by(environment, &elem(&1, 0))) == length(environment)
  end
  def valid_resolution?(_), do: false

  @doc "Run a bundled entry point in isolated Python with verified package origins."
  def bundled_args(assets, modules, entry, args) do
    # Each asset is {root, package}. Only these roots and explicit workload roots
    # enter sys.path; verify the package selected by Python before executing it.
    script = """
    import importlib.util, pathlib, runpy, sys
    n, m = int(sys.argv[1]), int(sys.argv[2])
    entry = sys.argv[3]
    pairs = list(zip(sys.argv[4:4+2*n:2], sys.argv[5:4+2*n:2]))
    roots = sys.argv[4+2*n:4+2*n+m]
    sys.path[:0] = list(dict.fromkeys([root for root, _ in pairs] + roots))
    for root, package in pairs:
        spec = importlib.util.find_spec(package)
        expected = pathlib.Path(root, package, '__init__.py').resolve()
        if spec is None or spec.origin is None or pathlib.Path(spec.origin).resolve() != expected:
            raise RuntimeError('bundled package origin mismatch')
    sys.argv = [entry] + sys.argv[4+2*n+m:]
    runpy.run_module(entry, run_name='__main__')
    """
    ["-I", "-c", script, Integer.to_string(length(assets)), Integer.to_string(length(modules)), entry] ++
      Enum.flat_map(assets, fn {root, package} -> [root, package] end) ++ modules ++ args
  end
end

defmodule SnakeBridge.Env.Compatibility do
  @moduledoc """
  Deployment compatibility selects a binding. Dispatch still requires an exact request grant.
  No observation fingerprint or generation ID alone implies permission.
  """
  def approve(deployment_id, authority, bindings, evidence, policy)
      when is_binary(deployment_id) and is_map(authority) and is_map(bindings) and map_size(bindings) in 1..4096 and is_function(policy, 4) do
    case policy.(deployment_id, authority, bindings, evidence) do
      {:ok, claims} when is_map(claims) ->
        {:ok, %{deployment_id: deployment_id, authority: authority, bindings: bindings, claims: claims}}
      {:error, _} = error -> error
      _ -> {:error, :compatibility_not_established}
    end
  end

  def permit(%{deployment_id: deployment, authority: authority, bindings: bindings, claims: claims},
             %{"operation_id" => op, "interface_id" => interface} = contract, authority) do
    with true <- map_size(contract) == 2 and is_binary(op) and is_binary(interface),
         {:ok, id} when is_binary(id) and byte_size(id) > 0 <- Map.fetch(bindings, contract) do
      {:ok, %{deployment_id: deployment, authority: authority, contract: contract, binding_id: id, claims: claims}}
    else
      _ -> {:error, :unapproved_contract}
    end
  end
  def permit(_, _, _), do: {:error, :stale_compatibility_approval}
end
