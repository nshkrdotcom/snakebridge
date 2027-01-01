# Executed only inside a newly compiled, extracted-package consumer. All foreign
# deployments and generated wrapper artifacts are explicitly pinned host inputs.
defmodule SnakeBridge.Foundation.PublicSlice do
  alias Snakepit.Core.{Catalog, Definition, Outcome, Target, Value.Bytes}
  @languages ~w(python rust)

  defmodule Echo do
    @behaviour Snakepit.Core.Executor
    def invoke(_target, request, _opts) do
      %Snakepit.Core.Invocation{input: input} = request.operation
      %{Outcome.completed(request, input) | result_validity: :valid}
    end
  end

  # Runtime's documented implementation slot wires the same real fixed-member
  # Pool to its registry. This test adapter makes no admission/scheduling choice.
  defmodule FixedPool do
    def start_link(opts),
      do:
        apply(Snakepit.Pool, :start_link, [
          Keyword.take(opts, [:name, :id, :members, :max_active, :max_queue])
        ])

    def child_spec(opts),
      do: %{id: Keyword.fetch!(opts, :id), start: {__MODULE__, :start_link, [opts]}}

    def invoke(pid, request, opts), do: apply(Snakepit.Pool, :invoke, [pid, request, opts])
    def open_scope(pid, owner, opts), do: apply(Snakepit.Pool, :open_scope, [pid, owner, opts])
    def close_scope(pid, scope, opts), do: apply(Snakepit.Pool, :close_scope, [pid, scope, opts])

    def release(pid, scope, handles, opts),
      do: apply(Snakepit.Pool, :release, [pid, scope, handles, opts])
  end

  def run(graph, input) do
    true = input["schema"] == "snakebridge.artifact-inputs/1"

    if graph != "authoring" do
      for module <- [SnakeBridge.Compiler, SnakeBridge.Observer] do
        false = Code.ensure_loaded?(module)
      end
    end

    generated = Map.fetch!(input, "generated")
    true = Enum.sort(Map.keys(generated)) == @languages
    modules = Map.new(generated, fn {lang, spec} -> {lang, generated!(spec)} end)

    applications =
      case graph do
        "runtime-only" ->
          [:snakebridge_runtime]

        "external-service" ->
          [:snakebridge]

        "direct" ->
          [:snakebridge, :snakepit_sub]

        "independent" ->
          [:snakebridge, :snakepit_sub_ind]

        "both-providers" ->
          [:snakebridge, :snakepit_sub, :snakepit_sub_ind]

        "pooled-independent" ->
          [:snakebridge, :snakepit_sub_ind, :snakepit_pool, :snakepit_runtime]
      end

    for app <- applications, do: {:ok, _} = Application.ensure_all_started(app)
    native = native_selection!(graph, input)

    facts =
      case graph do
        "runtime-only" ->
          runtime(generated, modules)

        "external-service" ->
          external(input, generated, modules)

        name when name in ~w(direct independent both-providers pooled-independent) ->
          sessions(name, input, generated, modules)
      end

    %{
      schema: "snakebridge.artifact-result/1",
      graph: graph,
      status: "passed",
      observations: facts,
      native: native
    }
  end

  @doc "Execute one real generated semantic cell; native allocation/causal gates are joined separately."
  def matrix(cell, input, entry, semantic \\ nil) do
    language = cell["language"]
    true = language in @languages and entry["language"] == language

    true =
      entry["interaction"] == cell["interaction"] and entry["channel"]["kind"] == cell["carrier"]

    true =
      entry["custody"]["provider"] == cell["custody"] and
        Map.get(entry["custody"], "route", "local") == cell["route"]

    true = cell["variant"] in ~w(full lean)
    true = cell["variant"] != "lean" or cell["interaction"] == "custody_only"

    if cell["carrier"] == "tls" do
      {:carrier, Snakepit.Carrier.TLS, route} = channel(entry["channel"])
      true = route.role == :accept and apply(Snakepit.Carrier.TLS, :valid_spec?, [route])
    end

    if cell["route"] == "remote" do
      true = entry["execution_host_id"] != input["controller_host_id"]

      true =
        entry["topology"] == "two_host" and entry["forwarded"] == false and
          entry["emulated"] == false
    end

    spec = Map.fetch!(input["generated"], language)
    module = generated!(spec, "generated/lib")
    provider = if cell["custody"] == "direct", do: :snakepit_sub, else: :snakepit_sub_ind
    {:ok, _} = Application.ensure_all_started(provider)
    {:ok, _} = Application.ensure_all_started(:snakebridge)

    native =
      if cell["route"] == "local" do
        selected = input["native_selection"]
        true = selected["target"] == cell["target"] and selected["variant"] == cell["variant"]
        native_selection!(cell["custody"], input)
      else
        []
      end

    acquire([entry], [], input, input["generated"], fn [{_, pid}] ->
      %{state: %{facts: facts}, custody: %{original_handle: original_handle}} =
        :sys.get_state(pid)

      original = facts.original_identity
      true = original["mode"] == cell["route"] <> "_" <> cell["custody"]
      true = is_integer(facts.os_pid) and facts.os_pid > 0 and facts.freshness == :authoritative
      if cell["route"] == "remote", do: true = original["host_id"] == entry["execution_host_id"]
      native_status = native_status!(cell, original_handle, facts)
      {:ok, context} = apply(SnakeBridge.Direct, :context, [pid])
      observations = calls(spec, module, context)

      semantic_observation =
        if is_function(semantic, 3), do: semantic.(language, module, context), else: nil

      %{state: %{facts: after_facts}} = :sys.get_state(pid)

      true =
        after_facts.original_identity == original and after_facts.custody_ref == facts.custody_ref

      %{
        "schema" => "snakebridge.foundation.vertical/1",
        "state" => "executed_passed",
        "cell" => cell,
        "coverage" => "generated_application_semantics_and_owned_cleanup",
        "native" => native,
        "native_status" => native_status,
        "custody_ref" => facts.custody_ref,
        "original_mode" => original["mode"],
        "original_host_id" => original["host_id"],
        "original_os_pid" => facts.os_pid,
        "containment" => to_string(facts.containment_actual),
        "calls" => observations,
        "semantic_history" => semantic_observation
      }
    end)
  end

  defp native_status!(cell, handle, facts) do
    owner = if cell["custody"] == "direct", do: Sub, else: SubInd
    {:ok, status} = apply(owner, :status, [handle])
    true = status.freshness == :authoritative and status.pid == facts.os_pid
    true = status.id == handle.id and status.incarnation == handle.incarnation
    capabilities = status.capabilities

    expected_target =
      case {to_string(capabilities.platform), to_string(capabilities.arch)} do
        {"linux", "x86_64"} -> "x86_64-unknown-linux-gnu"
        {"linux", "aarch64"} -> "aarch64-unknown-linux-gnu"
        {"windows", "x86_64"} -> "x86_64-pc-windows-msvc"
        {"windows", "aarch64"} -> "aarch64-pc-windows-msvc"
      end

    true = expected_target == cell["target"] and capabilities.native_version == "0.2.0"
    true = capabilities.native_variant == cell["variant"]

    true =
      capabilities.native_product == if(cell["custody"] == "direct", do: "subd", else: "subd_ind")

    %{"selected" => selected, "resources" => resources} = status.interaction

    true =
      Enum.sort(Map.keys(resources)) ==
        ~w(data_candidates data_listeners data_live data_retiring drain_timers engines readers retention_engines scratch_bytes writers)

    true = Enum.all?(resources, fn {_, count} -> is_integer(count) and count >= 0 end)

    if cell["interaction"] == "custody_only" do
      false = selected
      true = Enum.all?(resources, fn {_, count} -> count == 0 end)
      true = status.stdin_closed? and status.streams == %{} and status.retained_bytes == 0
    else
      true =
        selected and resources["engines"] == 1 and resources["readers"] > 0 and
          resources["retention_engines"] > 0

      if cell["interaction"] == "managed", do: true = resources["writers"] == 1
      if cell["interaction"] == "hybrid", do: true = resources["writers"] == 0
    end

    %{
      "target" => expected_target,
      "version" => capabilities.native_version,
      "product" => capabilities.native_product,
      "variant" => capabilities.native_variant,
      "interaction" => status.interaction,
      "retained_bytes" => status.retained_bytes,
      "containment" => to_string(status.containment_actual),
      "freshness" => "authoritative"
    }
  end

  defp generated!(spec, library_root \\ "lib") do
    verify(spec["wrapper_path"], spec["wrapper_sha256"])
    verify(spec["exports_path"], spec["exports_sha256"])
    true = spec["exports_sha256"] == spec["release_id"]
    module = Module.safe_concat(String.split(Map.fetch!(spec, "module"), "."))
    true = Code.ensure_loaded?(module)

    source =
      module.module_info(:compile) |> Keyword.fetch!(:source) |> to_string() |> Path.expand()

    consumer = Path.expand(library_root) <> "/"
    true = String.starts_with?(source, consumer)
    true = sha(File.read!(source)) == spec["wrapper_sha256"]
    true = apply(module, :digest, []) == spec["release_id"]
    module
  end

  defp runtime(generated, modules) do
    for lang <- @languages do
      spec = generated[lang]

      copied =
        Enum.find(spec["calls"], &(&1["id"] == "copied")) ||
          raise "missing runtime copied witness"

      {:ok, ctx} =
        SnakeBridge.Context.new(
          %Target{authority_id: "artifact", selector: {:backend, "runtime-only"}},
          executor: Echo
        )

      result = invoke(modules[lang], copied, ctx, %{})
      true = result.status == :completed and is_nil(result.error)
      true = result.value == decode(Map.fetch!(copied, "runtime_input"), %{})
      %{language: lang, status: "completed", runtime_only: true}
    end
  end

  defp sessions(graph, input, generated, modules) do
    entries = get_in(input, ["sessions", graph]) || raise "missing graph sessions"

    expected =
      case graph do
        "direct" -> for l <- @languages, do: {l, "direct"}
        "independent" -> for l <- @languages, do: {l, "independent"}
        "both-providers" -> for l <- @languages, p <- ~w(direct independent), do: {l, p}
        "pooled-independent" -> for l <- @languages, _ <- 1..2, do: {l, "independent"}
      end

    true =
      Enum.sort(Enum.map(entries, &{&1["language"], &1["custody"]["provider"]})) ==
        Enum.sort(expected)

    acquire(entries, [], input, generated, fn opened ->
      direct =
        for {entry, pid} <- opened do
          {:ok, ctx} = apply(SnakeBridge.Direct, :context, [pid])

          %{
            language: entry["language"],
            provider: entry["custody"]["provider"],
            calls: calls(generated[entry["language"]], modules[entry["language"]], ctx)
          }
        end

      if graph == "pooled-independent",
        do: direct ++ pooled(opened, generated, modules),
        else: direct
    end)
  end

  defp acquire([], opened, _input, _generated, run), do: run.(Enum.reverse(opened))

  defp acquire([entry | rest], opened, input, generated, run) do
    spec = generated[entry["language"]]
    selected = session_profile!(spec["profile"], entry)
    {:ok, resolved} = apply(SnakeBridge.Launch, :resolve, [selected])

    options = [
      id: entry["id"],
      profile: selected,
      custody: custody(entry["custody"]),
      admission_policy: policy(resolved, input["principal"], entry["id"]),
      principal: input["principal"],
      channel: channel(entry["channel"]),
      interaction: interaction(entry["interaction"]),
      transport_config: credentials(entry["transport_config"] || %{})
    ]

    {:ok, pid} = apply(SnakeBridge.Direct, :start_link, [options])

    try do
      :ok = apply(SnakeBridge.Direct, :await_ready, [pid, 10_000])
      acquire(rest, [{entry, pid} | opened], input, generated, run)
    after
      case apply(SnakeBridge.Direct, :stop, [pid]) do
        {:ok, %{cleanup: {:confirmed, containment}}}
        when containment in [:strong, :group, :root] ->
          :ok

        result ->
          code =
            case result do
              {:error, %{code: code}} -> to_string(code)
              _ -> "unresolved"
            end

          IO.puts(
            JSON.encode!(%{
              schema: "snakebridge.artifact-cleanup/1",
              id: entry["id"],
              state: "unresolved",
              reason: code
            })
          )

          raise "original acquired native obligation remains unresolved"
      end
    end
  end

  defp pooled(opened, generated, modules) do
    groups = Enum.group_by(opened, fn {entry, _} -> entry["language"] end)

    pools =
      for {lang, entries} <- groups do
        members =
          Enum.map(entries, fn {_, pid} ->
            {:ok, m} = apply(SnakeBridge.Direct, :member, [pid])
            m
          end)

        [
          id: lang,
          workers: Enum.map(members, & &1.target),
          implementation: FixedPool,
          members: members,
          max_active: 2,
          max_queue: 4
        ]
      end

    {:ok, runtime} =
      apply(Snakepit.Runtime, :start_link, [
        [authority_id: "artifact-runtime", workers: [], pools: pools]
      ])

    try do
      for lang <- @languages do
        target = %Target{authority_id: "artifact-runtime", selector: {:pool, lang}}
        {:ok, ctx} = SnakeBridge.Context.new(target, executor: Snakepit.Executor)

        %{
          language: lang,
          via: "Runtime/Pool/Independent",
          calls: calls(generated[lang], modules[lang], ctx)
        }
      end
    after
      Supervisor.stop(runtime)
    end
  end

  defp external(input, generated, modules) do
    for app <- [:sub, :sub_host, :sub_core, :sub_ind_core, :snakepit_sub, :snakepit_sub_ind] do
      true = :code.lib_dir(app) == {:error, :bad_name}
    end

    entries =
      get_in(input, ["sessions", "external-service"]) || raise "external services required"

    true = Enum.sort(Enum.map(entries, & &1["language"])) == @languages

    for entry <- entries do
      %{"kind" => "tls", "spec" => %{"role" => "dial"} = route} = entry["channel"]
      true = Enum.sort(Map.keys(entry["channel"])) == ~w(kind spec)
      {:carrier, Snakepit.Carrier.TLS, tls} = channel(entry["channel"])
      true = apply(Snakepit.Carrier.TLS, :valid_spec?, [tls])
      {:ok, _, numeric_endpoint} = apply(Snakepit.Carrier.TLS, :numeric, [tls.endpoint_host])
      # Certificate identity is an independently approved field. Requiring a
      # distinct non-address identity makes this witness discriminate against
      # accidental host-name routing or certificate verification by route IP.
      true = is_binary(tls.peer_name) and tls.peer_name != tls.endpoint_host
      {:error, :numeric_address_required} = apply(Snakepit.Carrier.TLS, :numeric, [tls.peer_name])
      transport = credentials(entry["transport_config"])
      %{certfile: _, keyfile: _} = Map.fetch!(transport.credentials, route["credential_ref"])
      %{cacertfile: _} = Map.fetch!(transport.trust, route["trust_ref"])
      spec = generated[entry["language"]]
      {:ok, resolved} = apply(SnakeBridge.Launch, :resolve, [profile(spec["profile"])])
      {:ok, catalog} = Catalog.new(resolved.release, entry["id"], definitions(resolved.entries))

      hello = %{
        id: entry["id"],
        digest: resolved.deployment,
        release: resolved.release,
        catalog: catalog,
        handler: resolved.handler,
        principal: input["principal"],
        access_profile: resolved.access_profile,
        grant_ms: Map.fetch!(entry, "grant_ms")
      }

      options = [
        id: entry["id"],
        authority_id: "artifact-external",
        binding: Snakepit.Binding.Guest,
        binding_options: %{
          profile: hello,
          channel: {:carrier, Snakepit.Carrier.TLS, tls},
          transport_config: transport
        },
        catalog: catalog,
        ownership: :attached,
        admission_mode: :contract_bound,
        principal_resolver: fn _ -> {:ok, principal(input["principal"])} end,
        admission_policy: policy(resolved, input["principal"], entry["id"])
      ]

      target = %Target{authority_id: "artifact-external", selector: {:worker, entry["id"]}}

      attached(options, target, fn ctx ->
        %{
          language: entry["language"],
          no_sub: true,
          ownership: "attached_external",
          carrier: %{
            kind: "tls",
            role: "dial",
            protocol: "TLS1.3",
            authentication: "mutual",
            alpn: "snakepit-guest/4",
            endpoint_host: numeric_endpoint,
            port: tls.port,
            peer_name: tls.peer_name
          },
          capability_scope:
            ~w(real_pg3 controller_dial numeric_route independent_certificate_identity copied scoped_resources),
          calls: calls(spec, modules[entry["language"]], ctx)
        }
      end)
    end
  end

  @doc "Attach without process custody and observe actual conversation/owner retirement."
  def attached(options, %Target{} = target, run) when is_function(run, 1) do
    true = options[:ownership] == :attached
    prepared = apply(Snakepit.Worker.Endpoint, :prepare_options, [options])
    {:ok, endpoint} = apply(Snakepit.Worker.Endpoint, :start_link, [prepared])
    monitor = Process.monitor(endpoint)

    try do
      {:ok, subscription, ^endpoint, _initial} =
        apply(Snakepit.Worker.Endpoint, :subscribe, [endpoint, self()])

      {:ok, pinned} = apply(Snakepit.Worker.Direct, :pin, [target, endpoint])
      {:ok, context} = SnakeBridge.Context.new(target, pinned)
      observations = run.(context)
      end_at = System.monotonic_time(:millisecond) + 8000

      :ok =
        apply(Snakepit.Worker.Endpoint, :drain, [
          endpoint,
          [scope_policy: :close_scopes, timeout_ms: 8000]
        ])

      cleanup = drained!(endpoint, subscription, end_at)
      :ok = apply(Snakepit.Worker.Endpoint, :unsubscribe, [endpoint, subscription])
      GenServer.stop(endpoint, :normal, max(1, end_at - System.monotonic_time(:millisecond)))

      receive do
        {:DOWN, ^monitor, :process, ^endpoint, :normal} -> :ok
      after
        max(0, end_at - System.monotonic_time(:millisecond)) ->
          raise "attached endpoint owner has not retired within its original close end"
      end

      %{
        observations: observations,
        conversation_cleanup: cleanup,
        process_custody: "external_owner",
        process_cessation: "not_asserted"
      }
    after
      Process.demonitor(monitor, [:flush])
      # On a failed history this is local disposal only. It never supplies a
      # finalizer receipt or claims that an externally owned process ceased.
      if Process.alive?(endpoint), do: GenServer.stop(endpoint)
    end
  end

  defp drained!(endpoint, subscription, end_at) do
    state = apply(Snakepit.Worker.Endpoint, :status, [endpoint])

    cond do
      state.eligibility == :drained and state.cleanup_status == :clean and
          state.unresolved_cleanup_count == 0 ->
        true = Enum.all?(state.pending_effects, fn {_, count} -> count == 0 end)

        %{
          state: "complete",
          protocol_cleanup: "complete",
          local_effect_owners: "actual_down_observed",
          pending_effects: state.pending_effects,
          unresolved_cleanup_count: 0
        }

      state.eligibility == :quarantined ->
        raise "attached original conversation cleanup remains unresolved"

      true ->
        receive do
          {:snakepit_eligibility, ^subscription, _} -> drained!(endpoint, subscription, end_at)
        after
          max(0, end_at - System.monotonic_time(:millisecond)) ->
            raise "attached original conversation cleanup deadline; retain original external owner"
        end
    end
  end

  defp calls(spec, module, ctx) do
    steps = Map.fetch!(spec, "calls")
    required = ~w(copied retain borrow release stale close_scope)
    true = required -- Enum.map(steps, & &1["id"]) == []

    {_ctx, _values, receipts} =
      Enum.reduce(steps, {ctx, %{}, []}, fn step, {context, values, receipts} ->
        case step["kind"] do
          "open_scope" ->
            {:ok, scope} = SnakeBridge.Runtime.open_scope(context, "artifact-owner")

            {%{context | scope: scope, result_policy: :ref}, values,
             [%{id: step["id"], status: "completed"} | receipts]}

          "call" ->
            result = invoke(module, step, context, values)
            assess(result, step, values)

            values =
              if step["save"], do: Map.put(values, step["save"], result.value), else: values

            {context, values, [receipt(step, result) | receipts]}

          "release" ->
            result = SnakeBridge.Runtime.release(context, Map.fetch!(values, step["handle"]))
            assess(result, step, values)
            {context, values, [receipt(step, result) | receipts]}

          "close_scope" ->
            result = SnakeBridge.Runtime.close_scope(context)
            assess(result, step, values)
            {context, values, [receipt(step, result) | receipts]}

          _ ->
            raise "unsupported witness step"
        end
      end)

    Enum.reverse(receipts)
  end

  defp invoke(module, step, context, values) do
    function = String.to_existing_atom(Map.fetch!(step, "function"))
    true = String.ends_with?(Atom.to_string(function), "_outcome")
    args = Enum.map(Map.fetch!(step, "args"), &decode(&1, values))
    true = function_exported?(module, function, length(args) + 1)
    apply(module, function, [context | args])
  end

  defp assess(result, step, values) do
    true = Atom.to_string(result.status) == Map.fetch!(step, "expected_status")

    cond do
      Map.has_key?(step, "expected_error") ->
        true = to_string(result.error.code) == step["expected_error"]

      step["expected_handle"] == true ->
        true = is_struct(result.value, Snakepit.Core.Handle)
        true = is_nil(result.error)

      true ->
        true = is_nil(result.error)
        true = result.value == decode(Map.fetch!(step, "expected_value"), values)
    end
  end

  defp receipt(step, result),
    do: %{
      id: step["id"],
      status: to_string(result.status),
      request_id: result.request_id,
      attempt_id: result.attempt_id
    }

  defp decode(%{"bytes_hex" => hex} = x, _) when map_size(x) == 1,
    do: %Bytes{data: Base.decode16!(hex, case: :mixed)}

  defp decode(%{"reference" => name} = x, values) when map_size(x) == 1,
    do: Map.fetch!(values, name)

  defp decode(list, values) when is_list(list), do: Enum.map(list, &decode(&1, values))

  defp decode(map, values) when is_map(map),
    do: Map.new(map, fn {k, v} -> {k, decode(v, values)} end)

  defp decode(value, _), do: value

  defp definitions(entries),
    do:
      Enum.map(entries, fn e ->
        %Definition{
          ref: e["ref"],
          binding_id: e["binding_id"],
          adapter: SnakeBridge.Linked,
          spec: e,
          result: if(SnakeBridge.Linked.returns_handle?(e["output"]), do: :handle, else: :copy),
          consumes: SnakeBridge.Linked.handle_slots(e["parameters"], "consume"),
          mutates: SnakeBridge.Linked.handle_slots(e["parameters"], "borrow_mut")
        }
      end)

  @doc false
  def native_selection!(graph, input) do
    products =
      case graph do
        "direct" -> ["subd"]
        "independent" -> ["subd_ind"]
        "both-providers" -> ["subd", "subd_ind"]
        "pooled-independent" -> ["subd_ind"]
        _ -> []
      end

    if products == [] do
      []
    else
      selected = Map.fetch!(input, "native_selection")
      true = selected["mode"] in ~w(source prebuilt)
      true = Atom.to_string(Application.fetch_env!(:sub, :native)) == selected["mode"]
      true = Atom.to_string(Application.fetch_env!(:sub, :native_variant)) == selected["variant"]

      for product <- products do
        {:ok, actual} = apply(SubCore.Host.Artifact, :installed, [:sub, product])

        true =
          actual.product == product and actual.target == selected["target"] and
            actual.variant == selected["variant"]

        %{
          product: product,
          target: actual.target,
          variant: actual.variant,
          manifest_sha256: actual.manifest_sha256,
          sha256: actual.sha256,
          mode: selected["mode"]
        }
      end
    end
  end

  defp session_profile!(original, entry) do
    installed =
      if entry["installation_binding"],
        do: Map.put(original, "binding", entry["installation_binding"]),
        else: original

    selected = profile(installed)

    case selected.binding do
      {:local, path} ->
        binding = JSON.decode!(File.read!(path))
        true = binding["manifest_sha256"] == selected.manifest_sha256
        transport = JSON.decode!(File.read!(Map.fetch!(binding, "guest_transport")))

        local_direct =
          entry["custody"]["provider"] == "direct" and
            Map.get(entry["custody"], "route", "local") == "local"

        linked =
          local_direct and entry["interaction"] == "managed" and
            entry["channel"]["kind"] == "stdio"

        true = Map.get(transport, "qualified_linked_custody", false) == linked
        true = transport["bootstrap"] == true

        expected =
          case entry["channel"]["kind"] do
            "stdio" -> "managed"
            "local" -> "local"
            "tls" -> "tls"
          end

        true = transport["kind"] == expected

      {:remote, _} ->
        true = entry["custody"]["route"] == "remote"
    end

    selected
  end

  @doc false
  def profile(p) do
    binding =
      case p["binding"] do
        %{"kind" => "local", "path" => path} ->
          {:local, path}

        %{"kind" => "remote", "manifest" => m, "transport" => t} ->
          {:remote, %{manifest: m, transport: t}}
      end

    %{
      language: p["language"],
      digest: p["digest"],
      manifest: p["manifest"],
      manifest_sha256: p["manifest_sha256"],
      exports: p["exports"],
      binding: binding
    }
  end

  defp custody(%{"route" => "remote", "provider" => provider} = c) do
    route =
      closed_atoms(
        Map.fetch!(c, "agent"),
        ~w(address port data_address data_port server_name certfile keyfile cacertfile profiles)a
      )

    true =
      Enum.sort(Map.keys(route)) ==
        ~w(address cacertfile certfile data_address data_port keyfile port profiles server_name)a

    host = Map.fetch!(c, "host_id")

    module =
      case provider do
        "direct" -> SubRemote
        "independent" -> SubIndRemote
      end

    {:ok, client} = apply(module, :client, [[route: {:agent, host}, routes: %{host => route}]])

    common = %{
      provider:
        if(provider == "direct", do: Snakepit.Sub.Binding, else: Snakepit.Sub.Independent),
      client: client,
      namespace: Base.decode16!(Map.fetch!(c, "namespace"), case: :lower),
      profile: Map.fetch!(c, "profile"),
      containment: containment(c["containment"])
    }

    if provider == "direct",
      do: Map.put(common, :guest_ttl_ms, Map.fetch!(c, "guest_ttl_ms")),
      else:
        Map.merge(common, %{record: Map.fetch!(c, "record"), lease_ms: Map.fetch!(c, "lease_ms")})
  end

  defp custody(%{"provider" => "direct"}), do: %{provider: Snakepit.Sub.Binding}

  defp custody(%{"provider" => "independent"} = c) do
    {:ok, client} = apply(SubInd.Local, :client, [[host_id: Map.fetch!(c, "host_id")]])

    %{
      provider: Snakepit.Sub.Independent,
      client: client,
      namespace: Base.decode16!(c["namespace"], case: :lower),
      record: c["record"],
      containment:
        case(c["containment"]) do
          "strong" -> :strong
          "group" -> :group
        end,
      lease_ms: Map.fetch!(c, "lease_ms")
    }
  end

  defp containment("strong"), do: :strong
  defp containment("group"), do: :group
  @doc false
  def channel(%{"kind" => "stdio"}), do: :stdio
  def channel(%{"kind" => "local"}), do: :local

  def channel(%{"kind" => "tls", "spec" => spec}),
    do:
      {:carrier, Snakepit.Carrier.TLS,
       closed_atoms(
         spec,
         ~w(role bind_address advertised_host endpoint_host port peer_name credential_ref trust_ref connect_timeout_ms handshake_timeout_ms)a
       )}

  defp interaction("managed"), do: :managed
  defp interaction("custody_only"), do: :custody_only
  defp interaction("hybrid"), do: :hybrid
  @doc false
  def credentials(c) when map_size(c) == 0, do: %{}

  def credentials(%{"credentials" => credentials, "trust" => trust} = c) do
    true = Enum.sort(Map.keys(c)) == ~w(credentials trust)

    true =
      is_map(credentials) and map_size(credentials) in 1..64 and is_map(trust) and
        map_size(trust) in 1..64

    %{
      credentials:
        Map.new(credentials, fn {ref, paths} ->
          true = Enum.sort(Map.keys(paths)) == ~w(certfile keyfile)
          {ref, closed_atoms(paths, ~w(certfile keyfile)a)}
        end),
      trust:
        Map.new(trust, fn {ref, paths} ->
          true = Enum.sort(Map.keys(paths)) == ~w(cacertfile)
          {ref, closed_atoms(paths, ~w(cacertfile)a)}
        end)
    }
  end

  defp closed_atoms(map, allowed),
    do:
      Map.new(map, fn {k, v} ->
        key = Enum.find(allowed, &(Atom.to_string(&1) == k)) || raise "unknown host option"

        {key,
         if(key == :role,
           do:
             case(v) do
               "dial" -> :dial
               "accept" -> :accept
             end,
           else: v
         )}
      end)

  defp policy(resolved, expected_principal, deployment_id) do
    bindings = Map.new(resolved.entries, &{&1["ref"], &1["binding_id"]})

    fn request, authority, access ->
      ordinary =
        access.catalog_id == resolved.release and access.deployment_id == deployment_id and
          Map.get(bindings, access.dispatch.ref) == access.binding_id and
          not is_nil(access.binding_id)

      control =
        is_nil(access.dispatch.ref) and access.dispatch.namespace == "snakepit.resource" and
          access.dispatch.name in ~w(open_scope close_scope release)

      if access.principal == principal(expected_principal) and (ordinary or control) do
        evidence = %Snakepit.Core.Admission.Evidence{
          authority: authority,
          deployment_id: deployment_id,
          bindings: bindings,
          isolation: :external,
          capabilities: resolved.handler["capabilities"]
        }

        grant = %Snakepit.Core.Admission.Grant{
          authority: authority,
          deployment_id: deployment_id,
          request: request,
          access: access
        }

        {:ok, evidence, grant}
      else
        {:error, Snakepit.Core.Error.new(:admission_denied)}
      end
    end
  end

  defp principal(p),
    do:
      struct!(Snakepit.Core.Principal,
        kind:
          case(p["kind"]) do
            "authenticated" -> :authenticated
            "local_host" -> :local_host
          end,
        subject: p["subject"],
        tenant: p["tenant"],
        delegation_id: p["delegation_id"]
      )

  defp verify(path, expected) do
    true = is_binary(path) and Path.type(path) == :absolute
    {:ok, %{type: :regular, size: size}} = File.lstat(path)
    true = size <= 16_777_216
    true = sha(File.read!(path)) == expected
  end

  defp sha(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
end
