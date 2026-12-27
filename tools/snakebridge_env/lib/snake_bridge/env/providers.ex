defmodule SnakeBridge.Env.Providers.Existing do
  @moduledoc false
  @behaviour SnakeBridge.Env.Provider
  def resolve(spec, opts),
    do: SnakeBridge.Env.existing(Keyword.get(opts, :python, spec.python), opts)

  def preparation_plan(_, _), do: {:ok, []}
end

defmodule SnakeBridge.Env.Providers.Venv do
  @moduledoc "Explicit stdlib venv/pip plan. Running the plan is an application-owned operation."
  @behaviour SnakeBridge.Env.Provider
  def resolve(spec, opts),
    do: SnakeBridge.Env.existing(Keyword.get(opts, :python, spec.python), opts)

  def executable(root),
    do:
      Path.join(
        root,
        if(match?({:win32, _}, :os.type()), do: "Scripts/python.exe", else: "bin/python")
      )

  def preparation_plan(spec, opts) do
    root = Keyword.get(opts, :directory)
    python = Keyword.get(opts, :base_python, spec.python)

    with true <-
           is_binary(root) and Path.type(root) == :absolute and is_list(spec.packages) and
             Enum.all?(spec.packages, &is_binary/1),
         {:ok, base} <- SnakeBridge.Env.existing(python, []) do
      executable = executable(root)

      plan = [{base.executable, ["-m", "venv", root]}]

      {:ok,
       if(spec.packages == [],
         do: plan,
         else: plan ++ [{executable, ["-m", "pip", "install", "--" | spec.packages]}]
       )}
    else
      false -> {:error, :invalid_preparation_plan}
      {:error, _} = error -> error
    end
  end
end

defmodule SnakeBridge.Env.Providers.Uv do
  @moduledoc "Explicit uv project synchronization plan. No boot-time installation."
  @behaviour SnakeBridge.Env.Provider
  def resolve(spec, opts),
    do: SnakeBridge.Env.existing(Keyword.get(opts, :python, spec.python), opts)

  def preparation_plan(_spec, opts) do
    directory = Keyword.get(opts, :directory)

    with true <- is_binary(directory) and Path.type(directory) == :absolute,
         uv when is_binary(uv) <- System.find_executable("uv") do
      {:ok, [{uv, ["sync", "--locked", "--project", directory]}]}
    else
      false -> {:error, :invalid_preparation_plan}
      nil -> {:error, :uv_unavailable}
    end
  end
end
