defmodule SnakeBridge.Compiler.Surface do
  @moduledoc """
  Reviewable operation plans over recorded inventories. A pin detects drift.
  It grants no authority to import a package, load a binary or execute a call.
  """
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Frontend, Identity, Observation, PublicAPI, SemanticIR}

  defmodule Snapshot do
    @moduledoc false
    @enforce_keys [:id, :libraries, :emission]
    defstruct @enforce_keys
  end

  @opaque snapshot :: %Snapshot{id: binary(), libraries: list(), emission: list()}

  @spec plan(list(), :preferred | :full) :: {:ok, snapshot()} | {:error, term()}

  def plan(libraries, mode \\ :preferred)

  def plan(libraries, mode) when mode in [:preferred, :full] do
    with true <- libraries != [] and Observation.bounded_list?(libraries, 128),
         {:ok, plans} <- Observation.collect(libraries, &library(&1, mode)),
         paths = Enum.map(plans, &String.downcase(Compiler.output_path(&1.module))),
         true <- length(paths) == length(Enum.uniq(paths)) do
      ordered = Enum.sort_by(plans, & &1.module)
      reports = Enum.map(ordered, & &1.report)
      emission = Enum.map(ordered, & &1.emission)
      {:ok, %Snapshot{id: plan_id(reports, emission), libraries: reports, emission: emission}}
    else
      false -> {:error, :invalid_inventory_or_duplicate_path}
      error -> error
    end
  end

  def plan(_, _), do: {:error, :invalid_surface}

  @doc "Public review view. Internal validated lowering records stay with the trusted build plan."
  @spec review(snapshot()) :: map()
  def review(%Snapshot{} = plan), do: %{id: plan.id, libraries: plan.libraries}

  def generate(libraries, mode \\ :preferred, expected \\ nil) do
    with {:ok, plan} <- plan(libraries, mode), do: emit(plan, expected)
  end

  @doc "Emit the exact reviewed in-memory plan. No inventory or language selection here."
  @spec emit(snapshot(), binary() | nil) :: {:ok, list()} | {:error, term()}
  def emit(%Snapshot{id: id, libraries: reports, emission: records}, expected \\ nil) do
    with true <- id == plan_id(reports, records) and (is_nil(expected) or expected == id),
         true <- length(reports) == length(records),
         {:ok, builds} <-
           Observation.collect(Enum.zip(reports, records), fn {report, record} ->
             emit_library(report, record, id)
           end),
         paths =
           for(
             build <- builds,
             file <- build.elixir ++ build.guest,
             do: String.downcase(file.path)
           ),
         :ok <-
           if(length(paths) == length(Enum.uniq(paths)), do: :ok, else: {:error, :duplicate_path}) do
      {:ok, builds}
    else
      false -> {:error, :plan_changed}
      error -> error
    end
  end

  defp plan_id(reports, records), do: digest({"snakebridge.surface/3", reports, records})

  defp library(%{language: :python, module: mod, runtime_profile: profile}, mode) do
    if Compiler.module?(mod) and SnakeBridge.Compiler.Deployment.runtime_profile?(profile) do
      report = %{
        module: mod,
        language: "python",
        mode: to_string(mode),
        kind: "runtime_profile",
        runtime_profile: profile,
        entries: [],
        blockers: [],
        coverage: "explicit_runtime_profile",
        public_api: [],
        evidence_id: digest(profile["installed_sources"])
      }

      {:ok, %{module: mod, report: report, emission: %{frontend: :runtime_profile, rows: []}}}
    else
      {:error, :invalid_runtime_profile}
    end
  end

  defp library(%{language: lang, module: mod, observation: obs} = lib, mode) when is_map(obs) do
    with true <-
           Compiler.module?(mod) and
             hd(String.split(mod, ".")) not in ["Elixir", "SnakeBridge", "Snakepit"],
         true <- Identity.valid_origin?(obs["library_origin"]),
         {:ok, frontend} <- Frontend.select(lang, Map.get(lib, :frontend)),
         {:ok, inventory} <- frontend.inventory(obs, mod),
         {:ok, routes} <- validate_inventory(inventory, lang),
         {:ok, projected} <- PublicAPI.apply_to(inventory, Map.get(lib, :public_api), routes),
         {:ok, qualified} <- qualify(projected, Map.get(lib, :equivalences, %{}), routes),
         rows = Enum.sort_by(qualified, & &1.route),
         {:ok, rules} <- rules(lib, routes, mode) do
      entries = Enum.map(rows, &decide(&1, rules, mod))
      selected = Enum.filter(entries, &(&1.status == "selected"))
      limit = if mode == :preferred, do: 64, else: 1024
      selected_routes = MapSet.new(selected, & &1.route)

      public =
        for row <- rows,
            MapSet.member?(selected_routes, row.route),
            do: PublicAPI.describe(mod, row)

      projections =
        for row <- rows, MapSet.member?(selected_routes, row.route), do: row.projection

      blockers =
        blockers(lib, public, selected, limit, entries, projections)

      evidence =
        Map.new(obs, fn
          {key, list} when key in ["symbols", "failures"] and is_list(list) ->
            {key, Enum.sort(list)}

          pair ->
            pair
        end)

      report = %{
        deployment_policy: Map.get(lib, :deployment_policy),
        public_api: public,
        public_api_id: PublicAPI.digest(public),
        identity_encoding: Identity.encoding(),
        module: mod,
        language: to_string(lang),
        mode: to_string(mode),
        coverage: Map.get(obs, "coverage", "supplied_inventory"),
        entries: entries,
        blockers: blockers,
        resolution: Map.get(obs, "resolution", "unverified"),
        evidence_id: digest({evidence, rows}),
        docs_id: digest(Enum.map(rows, &{&1.route, &1.doc})),
        operations_id:
          digest(Enum.map(selected, &Map.take(&1.operation, [:operation_id, :interface_id])))
      }

      {:ok, %{module: mod, report: report, emission: %{frontend: frontend, rows: projections}}}
    else
      false -> {:error, :invalid_namespace_or_origin}
      error -> error
    end
  end

  defp library(_, _), do: {:error, :invalid_library}

  defp blockers(lib, public, selected, limit, entries, projections) do
    cond do
      Map.get(lib, :public_api) not in [nil, public] ->
        ["public_api_drift"]

      selected == [] ->
        ["empty_selection"]

      length(selected) > limit ->
        ["review_selection_budget"]

      Enum.any?(entries, &(&1.status == "blocked")) ->
        ["unsupported_explicit_selection"]

      length(Enum.uniq_by(selected, &{&1.operation.operation_id, &1.operation.interface_id})) !=
          length(selected) ->
        ["ambiguous_dispatch_pair"]

      length(Enum.uniq_by(selected, & &1.name)) != length(selected) ->
        ["name_collision"]

      Compiler.validate_selection(projections) != :ok ->
        ["invalid_export_surface"]

      true ->
        []
    end
  end

  # The planner projects review data from IR. Frontends cannot provide an
  # independent version of the semantic contract or omit the public arity.
  defp qualify(rows, mappings, routes) when is_map(mappings) do
    if Enum.all?(Map.keys(mappings), &MapSet.member?(routes, &1)) do
      Observation.collect(rows, fn row ->
        qualify_row(row, mappings)
      end)
    else
      {:error, :unqualified_mapping}
    end
  end

  defp qualify(_, _, _), do: {:error, :unqualified_mapping}

  defp qualify_row(row, mappings) do
    case Map.fetch(mappings, row.route) do
      :error ->
        {:ok, row}

      {:ok, mapping} when not is_nil(row.projection) ->
        with {:ok, ir} <- SemanticIR.qualify(row.projection.ir, mapping),
             do: {:ok, put_in(row.projection.ir, ir)}

      _ ->
        {:error, :unqualified_mapping}
    end
  end

  defp validate_inventory(rows, language) do
    valid = fn
      %{
        reason: nil,
        selection: %{name: name},
        projection: %{name: name, arity: arity, ir: %SemanticIR{language: ^language}}
      } ->
        Compiler.name?(name) and arity in 1..255

      %{reason: reason, projection: nil} when is_binary(reason) ->
        true

      _ ->
        false
    end

    with true <- Observation.bounded_list?(rows, 4096) and Enum.all?(rows, valid),
         routes = MapSet.new(rows, & &1.route),
         true <- MapSet.size(routes) == length(rows) do
      {:ok, routes}
    else
      false -> {:error, :invalid_frontend_inventory}
    end
  end

  defp rules(lib, routes, mode) do
    include = if mode == :preferred, do: Map.get(lib, :preferred, :auto), else: :auto

    with {:ok, excluded} <- route_set(Map.get(lib, :exclude, []), routes),
         {:ok, included} <-
           if(include == :auto, do: {:ok, :auto}, else: route_set(include, routes)),
         true <- included == :auto or MapSet.disjoint?(included, excluded) do
      {:ok, %{mode: mode, include: included, exclude: excluded}}
    else
      _ -> {:error, :invalid_selection_rules}
    end
  end

  defp route_set(list, routes) when is_list(list) do
    set = MapSet.new(list)
    if MapSet.size(set) == length(list) and MapSet.subset?(set, routes), do: {:ok, set}
  end

  defp route_set(_, _), do: :error

  defp decide(row, rules, mod) do
    requested = rules.include != :auto and MapSet.member?(rules.include, row.route)

    {status, reason} =
      selection(row, rules, requested)

    name = row.selection.name
    evidence_ref = digest(row.provenance)

    operation =
      if status == "selected" do
        Map.merge(SemanticIR.review(row.projection.ir), %{
          namespace: mod,
          name: name,
          arities: Compiler.arities(row.projection),
          route: row.route,
          execution: "single_result",
          cancellation: "no_rollback",
          limits: "core_value",
          errors: "snakepit_outcome",
          provenance_ref: evidence_ref,
          origin: row.projection.ir.origin.family,
          origin_status: to_string(row.projection.ir.origin.status),
          projection: row.projection.ir.projection
        })
      end

    %{
      route: row.route,
      projection: row.projection && row.projection.ir.projection,
      name: name,
      status: status,
      reason: reason,
      operation: operation,
      evidence_ref: evidence_ref
    }
  end

  defp selection(row, rules, requested) do
    cond do
      row.reason != nil -> {if(requested, do: "blocked", else: "unsupported"), row.reason}
      MapSet.member?(rules.exclude, row.route) -> {"excluded", "consumer"}
      requested -> {"selected", "consumer"}
      rules.mode == :full -> {"selected", "supported"}
      rules.include == :auto and row.root -> {"selected", "public_root"}
      true -> {"omitted", "outside_preferred"}
    end
  end

  defp emit_library(
         %{kind: "runtime_profile", blockers: []} = report,
         %{frontend: :runtime_profile, rows: []},
         plan_id
       ) do
    {:ok, %{report: Map.put(report, :plan_id, plan_id), elixir: [], guest: []}}
  end

  defp emit_library(%{blockers: [_ | _] = blockers}, _, _),
    do: {:error, {:review_required, blockers}}

  defp emit_library(report, %{frontend: frontend, rows: rows}, id) do
    ops = for %{status: "selected", operation: op} <- report.entries, do: op

    with {:ok, build} <- frontend.emit(report.module, rows, report.evidence_id) do
      declared =
        Enum.sort(
          for op <- ops, {name, arity} <- Compiler.exports([op]), do: {op.namespace, name, arity}
        )

      emitted =
        for artifact <- build.elixir,
            {name, arity} <- artifact.exports,
            do: {artifact.module, name, arity}

      expected_bindings =
        Map.new(ops, fn op ->
          {%{"operation_id" => op.operation_id, "interface_hash" => op.interface_id},
           op.binding_id}
        end)

      expected = expected_bindings |> Map.keys() |> Enum.sort()

      if expected == build.interfaces and expected_bindings == build.bindings and
           declared == Enum.sort(emitted) do
        info =
          Map.merge(report, %{
            generation_id: build.generation_id,
            interfaces: expected,
            plan_id: id
          })

        {:ok, Map.put(build, :report, info)}
      else
        {:error, :emitter_contract_mismatch}
      end
    end
  end

  defp digest(term), do: Identity.digest({"snakebridge.review/1", term})
end
