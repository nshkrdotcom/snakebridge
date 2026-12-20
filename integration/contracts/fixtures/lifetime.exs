# Disposable VM. lifetime.py opens OS witnesses before triggering the action.
Code.require_file("routes.exs", __DIR__)
alias Reference.Routes
[name] = System.argv()
route = Enum.find(Routes.all(), fn {lang, wire} -> "#{lang}-#{wire}" == name end)
{:ok, host} = DynamicSupervisor.start_link(strategy: :one_for_one)
Process.unlink(host)
client = Routes.connect(host, route, "lifetime")
%{status: :completed, value: pid} = Routes.call(route, client, :identity, [])
child = if match?({:win32, _}, :os.type()) do
  %{status: :completed, value: descendant} = Routes.call(route, client, :descendant, [])
  descendant
end
IO.puts("WITNESS " <> JSON.encode!([pid, child]))
case IO.read(:stdio, :line) |> String.trim() do
  "stop" -> :ok = SnakeBridge.Lite.stop(client)
  "owner" ->
    ref = Process.monitor(host)
    Process.exit(host, :kill)
    receive do
      {:DOWN, ^ref, :process, ^host, :killed} -> :ok
    after
      5_000 -> raise "owner still running"
    end
  "halt" -> System.halt(71)
  _ -> System.halt(72)
end
IO.puts("STOPPED")
IO.read(:stdio, :line)
