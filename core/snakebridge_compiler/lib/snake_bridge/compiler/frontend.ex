defmodule SnakeBridge.Compiler.Frontend do
  @moduledoc """
  Trusted build-time adapter contract. Observation acquisition/build effects are
  outside the compiler. Inventory rows contain canonical IR and validated lowering
  records; the shared Surface planner owns selection and review. An emitter consumes
  only selected records. Adapter modules are selected by trusted composition, never
  by decoding a package manifest into module atoms or runtime discovery.
  """
  @callback inventory(map(), String.t()) :: {:ok, [map()]} | {:error, term()}
  @callback emit(String.t(), [map()], String.t()) :: {:ok, map()} | {:error, term()}
  def builtin(:python), do: SnakeBridge.Compiler.PythonFrontend
  def builtin(:rust), do: SnakeBridge.Compiler.RustFrontend
  def builtin(_), do: nil
  def select(language, adapter \\ nil) do
    selected = adapter || builtin(language)
    if (selected == builtin(language) and not is_nil(selected)) or
         (selected not in [SnakeBridge.Compiler.PythonFrontend, SnakeBridge.Compiler.RustFrontend] and
           is_atom(selected) and selected != nil and
           function_exported?(selected, :inventory, 2) and function_exported?(selected, :emit, 3)),
      do: {:ok, selected}, else: {:error, :unsupported_frontend}
  end
end

defmodule SnakeBridge.Compiler.PythonFrontend do
  @behaviour SnakeBridge.Compiler.Frontend
  alias SnakeBridge.Compiler.{Bindings, Inventory}
  def inventory(obs, module), do: Inventory.python(obs, module)
  def emit(module, rows, evidence_id), do: Bindings.emit_python(module, rows, evidence_id)
end

defmodule SnakeBridge.Compiler.RustFrontend do
  @behaviour SnakeBridge.Compiler.Frontend
  alias SnakeBridge.Compiler.{Inventory, Rust}
  def inventory(obs, module), do: Inventory.rust(obs, module)
  def emit(module, rows, evidence_id), do: Rust.emit_plan(module, rows, evidence_id)
end
