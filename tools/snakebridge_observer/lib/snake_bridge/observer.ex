defmodule SnakeBridge.Observer do
  @moduledoc "Explicit effectful acquisition. Compiler consumes only recorded observations."
  def python_path do
    with app when is_atom(app) and not is_nil(app) <- Application.get_application(__MODULE__),
         path when is_list(path) <- :code.priv_dir(app) do
      {:ok, Path.join(List.to_string(path), "python")}
    else
      _ -> {:error, :observer_assets_unavailable}
    end
  end

  def profile(%SnakeBridge.Env.Resolution{} = resolution, args) when is_list(args) do
    with true <- SnakeBridge.Env.valid_resolution?(resolution),
         {:ok, path} <- python_path() do
      {:ok,
       [
         command: resolution.executable,
         args:
           SnakeBridge.Env.bundled_args(
             [{path, "snakebridge_observe"}],
             [],
             "snakebridge_observe",
             args
           ),
         env: resolution.environment
       ]}
    else
      false -> {:error, :invalid_environment_resolution}
      error -> error
    end
  end
end
