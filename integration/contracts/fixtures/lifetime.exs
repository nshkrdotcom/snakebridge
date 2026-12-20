# A disposable consumer VM, controlled from the outside by lifetime.py.
{:ok, host} = DynamicSupervisor.start_link(strategy: :one_for_one)
[python] = System.argv()
{:ok, client} = SnakeBridge.Direct.connect(host, :python, executable: python, module_roots: [__DIR__])
%{status: :completed, value: pid} = Reference.Python.identity(client.context, [], %{})
child = if match?({:win32, _}, :os.type()) do
  %{status: :completed, value: descendant} = SnakeBridge.call(client.context, "reference_guest", "descendant")
  descendant
end
IO.puts("WITNESS " <> JSON.encode!([pid, child]))
case IO.read(:stdio, :line) do
  "stop\n" ->
    :ok = SnakeBridge.Direct.stop(host, client)
    IO.puts("STOPPED")
    IO.read(:stdio, :line)
  "halt\n" -> System.halt(71)
  _ -> System.halt(72)
end
