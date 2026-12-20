# A disposable consumer VM, controlled from the outside by lifetime.py.
{:ok, host} = DynamicSupervisor.start_link(strategy: :one_for_one)
[python] = System.argv()
admit = fn request, authority ->
  contract = request.requirements.contract
  interfaces = if contract, do: %{contract["operation_id"] => contract["interface_id"]}, else: %{}
  {:ok,
   %Snakepit.Core.Admission.Evidence{authority: authority, deployment_id: "lifetime", isolation: :external, interfaces: interfaces},
   %Snakepit.Core.Admission.Grant{authority: authority, deployment_id: "lifetime", contract: contract}}
end
{:ok, client} = SnakeBridge.Lite.connect(host, :python, executable: python, module_roots: [__DIR__], admission_policy: admit)
%{status: :completed, value: pid} = Reference.Python.identity(client.context, [], %{})
child = if match?({:win32, _}, :os.type()) do
  %{status: :completed, value: descendant} = Reference.Python.descendant(client.context, [], %{})
  descendant
end
IO.puts("WITNESS " <> JSON.encode!([pid, child]))
case IO.read(:stdio, :line) do
  "stop\n" ->
    :ok = SnakeBridge.Lite.stop(client)
    IO.puts("STOPPED")
    IO.read(:stdio, :line)
  "halt\n" -> System.halt(71)
  _ -> System.halt(72)
end
