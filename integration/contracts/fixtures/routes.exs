defmodule Reference.Routes do
  @moduledoc "The same four managed deployments in the source, lifetime and detached consumers."
  alias Snakepit.Core.Admission

  def all, do: [rust: :socket, python: :grpc, rust: :stdio, python: :stdio]

  def paths do
    windows = match?({:win32, _}, :os.type())
    %{rust: Path.expand(if(windows, do: "../stage/reference_guest.exe", else: "../stage/reference_guest"), __DIR__),
      python: Path.expand(if(windows, do: "../../../.venv/Scripts/python.exe", else: "../../../.venv/bin/python"), __DIR__),
      modules: __DIR__, table: Path.expand("../stage/exports.json", __DIR__)}
  end

  def options({language, route}, id, paths \\ paths()) do
    modules = if language == :rust, do: [Reference.Rust, Reference.Hex], else: [Reference.Python]
    entries = Enum.flat_map(modules, &Map.to_list(&1.__snakebridge_bindings__()))
    bindings = Map.new(entries)
    true = map_size(bindings) == length(entries)
    policy = fn request, authority ->
      {:ok,
       %Admission.Evidence{authority: authority, deployment_id: "reference",
         isolation: :external, bindings: bindings},
       %Admission.Grant{authority: authority, deployment_id: "reference", request: request, binding_id: bindings[request.operation.ref]}}
    end
    containment = if match?({:win32, _}, :os.type()), do: :tree, else: :root
    opts = [id: id, transport: route, custody: :sub_direct, containment: containment, executable: Map.fetch!(paths, language),
            admission_policy: policy]
    if language == :python, do: Keyword.merge(opts, module_roots: [paths.modules], export_table: paths.table), else: opts
  end

  def connect(host, {language, _} = route, id, extra \\ []) do
    opts = Keyword.merge(options(route, id), extra)
    {:ok, client} = SnakeBridge.Lite.connect(host, language, opts)
    client
  end

  # Generated wrappers retain the language's actual calling convention.
  def call({:python, _}, client, name, args), do: apply(Reference.Python, name, [client.context, args, %{}])
  def call({:rust, _}, client, name, args), do: apply(Reference.Rust, name, [client.context | args])
end
