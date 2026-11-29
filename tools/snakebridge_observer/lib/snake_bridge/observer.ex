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
    with {:ok, path} <- python_path() do
      {:ok, [command: resolution.executable, args: ["-m", "snakebridge_observe" | args],
        env: [{"PYTHONPATH", path} | resolution.environment]]}
    end
  end
end
