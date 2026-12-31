# Generic generated-bindings execution oracle. Never imports authoring/compiler
# source or a hand-written foreign adapter; wrapper bytes are pinned emitted data.
defmodule SnakeBridge.FFI.Invoke do
  alias Snakepit.Core.Value.{Bytes,Extension}
  alias Snakepit.Core.Handle
  def run(input) do
    wrapper=Map.fetch!(input,"wrapper")
    true=sha(File.read!(wrapper))==input["wrapper_sha256"]
    [{module,_beam}]=Code.compile_file(wrapper)
    true=Atom.to_string(module)=="Elixir."<>input["module"]
    true=apply(module,:digest,[])==input["release_id"]
    {:ok,_}=Application.ensure_all_started(:snakepit_sub)
    {:ok,_}=Application.ensure_all_started(:snakebridge)
    {:ok,profile}=SnakeBridge.Launch.profile(input["releases"],input["language"],input["release_id"],input["deployment_sha256"])
    {:ok,resolved}=SnakeBridge.Launch.resolve(profile)
    id="ffi-" <> binary_part(input["deployment_sha256"],0,32)
    {:ok,pid}=SnakeBridge.Direct.start_link(id: id, profile: profile,admission_policy: policy(resolved,input["principal"],id),custody: %{provider: Snakepit.Sub.Binding},
      principal: input["principal"],interaction: :managed,channel: :stdio)
    try do
      :ok=SnakeBridge.Direct.await_ready(pid,10_000)
      {:ok,ctx}=SnakeBridge.Direct.context(pid)
      {_ctx,_values,live,observations}=Enum.reduce(input["scenario"]["steps"],{ctx,%{},MapSet.new(),[]},fn step,state -> step(module,step,state,input["workdir"]) end)
      effect_files = input["scenario"]["effect_files"]
      true = is_list(effect_files) and length(effect_files) <= 64 and Enum.uniq(effect_files) == effect_files
      effects=for name<-effect_files,into: %{} do
        true = is_binary(name) and byte_size(name) in 1..128 and Path.basename(name) == name and
          name not in [".", ".."] and not String.contains?(name, ["/", "\\", ":", <<0>>])
        path=Path.join(input["workdir"],name)
        value = case File.lstat(path) do
          {:error, :enoent} -> ""
          {:ok, %{type: :regular, size: size}} when size <= 65_536 ->
            bytes = File.open!(path, [:read, :binary], fn io ->
              case IO.binread(io, 65_537) do :eof -> ""; bytes when is_binary(bytes) -> bytes end
            end)
            true = byte_size(bytes) == size
            Base.encode16(bytes, case: :lower)
          _ -> raise "unbounded or substituted effect witness"
        end
        {name,value}
      end
      {:ok,proof}=SnakeBridge.Direct.stop(pid)
      {:confirmed,_}=proof.cleanup
      %{"schema"=>"snakebridge.ffi.observation/1","status"=>"completed","values"=>Enum.reverse(observations),
        "effects"=>effects,"live_objects"=>MapSet.size(live),"cleanup"=>if(MapSet.size(live)==0,do: "complete",else: "unresolved")}
    after
      if Process.alive?(pid),do: SnakeBridge.Direct.stop(pid)
    end
  end
  defp step(module,s,{ctx,values,live,observations},root) do
    case s["kind"] do
      "open_scope" ->
        {:ok,scope}=SnakeBridge.Runtime.open_scope(ctx,"ffi-owner")
        {%{ctx|scope: scope,result_policy: :ref},values,live,observations}
      "call" ->
        function=String.to_existing_atom(s["function"])
        true=String.ends_with?(s["function"],"_outcome")
        args=Enum.map(s["args"],&decode(&1,values,root))
        true=function_exported?(module,function,length(args)+1)
        result=apply(module,function,[ctx|args])
        true=result.status in [:completed,:rejected,:unknown]
        value=encode(result.value)
        error=if result.error,do: %{"code"=>to_string(result.error.code),"message"=>result.error.message},else: nil
        observation=%{"id"=>s["id"],"status"=>to_string(result.status),"value"=>value,"error"=>error}
        values=if s["save"],do: Map.put(values,s["save"],result.value),else: values
        live=handles(result.value, live)
        {ctx,values,live,[observation|observations]}
      "release" ->
        handle=Map.fetch!(values,s["handle"])
        %{status: :completed,error: nil}=SnakeBridge.Runtime.release(ctx,handle)
        {ctx,values,MapSet.delete(live,handle.id),observations}
      "close_scope" ->
        %{status: :completed,error: nil}=SnakeBridge.Runtime.close_scope(ctx)
        {ctx,values,MapSet.new(),observations}
      _ -> raise "unrecognized frozen scenario action"
    end
  end
  defp handles(%Handle{id: id}, found), do: MapSet.put(found, id)
  defp handles(%Extension{value: value}, found), do: handles(value, found)
  defp handles(%Bytes{}, found), do: found
  defp handles(list, found) when is_list(list), do: Enum.reduce(list, found, &handles/2)
  defp handles(map, found) when is_map(map), do: Enum.reduce(Map.values(map), found, &handles/2)
  defp handles(_, found), do: found
  defp decode(%{"bytes_hex"=>hex}=v,_,_) when map_size(v)==1,do: %Bytes{data: Base.decode16!(hex,case: :mixed)}
  defp decode(%{"reference"=>id}=v,values,_) when map_size(v)==1,do: Map.fetch!(values,id)
  defp decode(%{"case_file"=>name}=v,_,root) when map_size(v)==1 do
    true=Path.basename(name)==name and name not in [".",".."]
    Path.join(root,name)
  end
  defp decode(list,values,root) when is_list(list),do: Enum.map(list,&decode(&1,values,root))
  defp decode(map,values,root) when is_map(map),do: Map.new(map,fn {k,v}->{k,decode(v,values,root)} end)
  defp decode(value,_,_),do: value
  defp encode(%Bytes{data: bytes}),do: %{"bytes_hex"=>Base.encode16(bytes,case: :lower)}
  defp encode(%Handle{kind: kind}),do: %{"handle_kind"=>kind}
  defp encode(%Extension{namespace: namespace,name: name,value: value}),do: %{"extension"=>[namespace,name,encode(value)]}
  defp encode(list) when is_list(list),do: Enum.map(list,&encode/1)
  defp encode(map) when is_map(map),do: Map.new(map,fn {k,v}->{k,encode(v)} end)
  defp encode(value),do: value
  defp policy(resolved, expected_principal, deployment_id) do
    bindings = Map.new(resolved.entries, &{&1["ref"], &1["binding_id"]})
    fn request, authority, access ->
      ordinary = access.catalog_id == resolved.release and access.deployment_id == deployment_id and
        Map.get(bindings, access.dispatch.ref) == access.binding_id and not is_nil(access.binding_id)
      control = is_nil(access.dispatch.ref) and access.dispatch.namespace == "snakepit.resource" and
        access.dispatch.name in ~w(open_scope close_scope release)
      if access.principal == principal(expected_principal) and (ordinary or control) do
        evidence = %Snakepit.Core.Admission.Evidence{authority: authority, deployment_id: deployment_id,
          bindings: bindings, isolation: :external, capabilities: resolved.handler["capabilities"]}
        grant = %Snakepit.Core.Admission.Grant{authority: authority, deployment_id: deployment_id,
          request: request, access: access}
        {:ok, evidence, grant}
      else
        {:error, Snakepit.Core.Error.new(:admission_denied)}
      end
    end
  end
  defp principal(p), do: struct!(Snakepit.Core.Principal, kind: if(p["kind"] == "local_host", do: :local_host, else: :authenticated),
    subject: p["subject"], tenant: p["tenant"], delegation_id: p["delegation_id"])
  defp sha(bytes),do: Base.encode16(:crypto.hash(:sha256,bytes),case: :lower)
end
Mix.Task.run("app.config")
[input,output]=System.argv()
result=SnakeBridge.FFI.Invoke.run(JSON.decode!(File.read!(input)))
File.write!(output,JSON.encode!(result),[:exclusive])
