[mode, output] = System.argv()

if mode != "authored" do
  # Each mode runs in a separate BEAM. Replacing these three modules here is
  # deliberate: compare actual protoc output against the authored DSL rather
  # than assuming that a text comparison proves protobuf compatibility.
  Code.compiler_options(ignore_module_conflict: true)
  for file <- Path.wildcard(Path.join(mode, "**/*.pb.ex")), do: Code.compile_file(file)
end

alias Snakepit.Channel.Frame
alias Snakepit.Channel.Endpoint.Service

vectors =
  for {protocol, body} <- [
        {0, ""},
        {1, "{}"},
        {1, <<0, 255, 128>>},
        {300, String.duplicate("x", 128)}
      ] do
    encoded = Frame.encode(%Frame{protocol: protocol, body: body})
    decoded = Frame.decode(encoded)

    unless decoded.protocol == protocol and decoded.body == body,
      do: raise("protobuf round-trip failed")

    Base.encode64(encoded)
  end

methods =
  for {name, {request, request_stream}, {response, response_stream}, _options} <-
        Service.__rpc_calls__() do
    %{
      name: Atom.to_string(name),
      request: Atom.to_string(request),
      response: Atom.to_string(response),
      request_stream: request_stream,
      response_stream: response_stream
    }
  end
  |> Enum.sort_by(& &1.name)

File.write!(
  output,
  Jason.encode!(%{service: Service.__meta__(:name), vectors: vectors, methods: methods})
)
