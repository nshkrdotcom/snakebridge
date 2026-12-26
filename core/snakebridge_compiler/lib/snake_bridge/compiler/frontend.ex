defmodule SnakeBridge.Compiler.Frontend do
  @moduledoc """
  Trusted build-time adapter contract. Observation acquisition/build effects are
  outside the compiler. Inventory rows contain canonical IR and validated lowering
  records; the shared Surface planner owns selection and review. An emitter consumes
  only selected records. Adapter modules are selected by trusted composition, never
  by decoding a package manifest into module atoms or runtime discovery.
  """
  @callback declare(SnakeBridge.Compiler.Schema.signature(), map()) ::
              {:ok, struct()} | {:error, atom()}
  @optional_callbacks declare: 2
  @callback inventory(map(), String.t()) :: {:ok, [map()]} | {:error, term()}
  @callback emit(String.t(), [map()], String.t()) :: {:ok, map()} | {:error, term()}
  def builtin(:python), do: SnakeBridge.Compiler.PythonFrontend
  def builtin(:rust), do: SnakeBridge.Compiler.RustFrontend
  def builtin(_), do: nil
  # Only a trusted build shell supplies an adapter with captured exports.
  # Callbacks are deterministic transformations by contract. A module in a
  # manifest cannot select code. The compiler never probes the VM.
  def select(language, nil) do
    case builtin(language) do
      nil -> {:error, :unsupported_frontend}
      module -> {:ok, module}
    end
  end

  def select(language, %{language: language, module: mod, exports: exports})
      when is_atom(mod) and mod not in [nil, true, false] and is_list(exports) do
    if mod not in [SnakeBridge.Compiler.PythonFrontend, SnakeBridge.Compiler.RustFrontend] and
         {:inventory, 2} in exports and {:emit, 3} in exports,
       do: {:ok, mod},
       else: {:error, :unsupported_frontend}
  end

  def select(_, _), do: {:error, :unsupported_frontend}
end

defmodule SnakeBridge.Compiler.PythonFrontend do
  @moduledoc false
  @behaviour SnakeBridge.Compiler.Frontend
  alias SnakeBridge.Compiler.{Bindings, Inventory, OperationIR}

  def declare(signature, evidence),
    do: OperationIR.declared(:python, signature, evidence)

  def inventory(obs, module), do: Inventory.python(obs, module)
  def emit(module, rows, evidence_id), do: Bindings.emit_python(module, rows, evidence_id)
end

defmodule SnakeBridge.Compiler.RustFrontend do
  @moduledoc false
  @behaviour SnakeBridge.Compiler.Frontend
  alias SnakeBridge.Compiler.{Inventory, OperationIR, Rust}

  def declare(signature, evidence),
    do: OperationIR.declared(:rust, signature, evidence)

  def inventory(obs, module), do: Inventory.rust(obs, module)
  def emit(module, rows, evidence_id), do: Rust.emit_plan(module, rows, evidence_id)
end
