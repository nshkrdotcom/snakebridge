defmodule SnakeBridge.Compiler.Surface do
  @moduledoc """
  Reviewable operation plans over recorded inventories. A pin detects drift.
  It grants no authority to import a package, load a binary or execute a call.
  """
  alias SnakeBridge.Compiler
  alias SnakeBridge.Compiler.{Bindings, Inventory, Observation}

  def plan(libraries, mode \\ :preferred)
  def plan(libraries, mode) when mode in [:preferred, :full] do
    with true <- libraries != [] and Observation.bounded_list?(libraries, 128),
         {:ok, plans} <- Observation.collect(libraries, &library(&1, mode)),
         paths = Enum.map(plans, &String.downcase(Compiler.output_path(&1.module))),
         true <- length(paths) == length(Enum.uniq(paths)) do
      ordered = Enum.sort_by(plans, & &1.module)
      reports = Enum.map(ordered, & &1.report)
      {:ok, %{id: digest({"snakebridge.surface/1", reports}), libraries: reports}}
    else
      false -> {:error, :invalid_inventory_or_duplicate_path}
      error -> error
    end
  end
  def plan(_, _), do: {:error, :invalid_surface}

  def generate(libraries, mode \\ :preferred, expected \\ nil) do
    with {:ok, review} <- plan(libraries, mode),
         true <- is_nil(expected) or expected == review.id,
         index = Map.new(libraries, &{&1.module, &1}),
         {:ok, builds} <- Observation.collect(review.libraries, &emit(index[&1.module], &1, review.id)),
         paths = for(build <- builds, file <- build.elixir ++ build.guest, do: String.downcase(file.path)),
         :ok <- if(length(paths) == length(Enum.uniq(paths)), do: :ok, else: {:error, :duplicate_path}) do
      {:ok, builds}
    else
      false -> {:error, :plan_changed}
      error -> error
    end
  end

  defp library(%{language: lang, module: mod, observation: obs} = lib, mode) when is_map(obs) do
    with true <- Compiler.module?(mod) and hd(String.split(mod, ".")) not in ["Elixir", "SnakeBridge", "Snakepit"],
         {:ok, inventory} <- Inventory.read(lang, obs, mod),
         rows = Enum.sort_by(inventory, & &1.route),
         {:ok, rules} <- rules(lib, rows, mode) do
      entries = Enum.map(rows, &decide(&1, rules, mod))
      selected = Enum.filter(entries, &(&1.status == "selected"))
      limit = if mode == :preferred, do: 64, else: 1024
      blockers = cond do
        selected == [] -> ["empty_selection"]
        length(selected) > limit -> ["review_selection_budget"]
        Enum.any?(entries, &(&1.status == "blocked")) -> ["unsupported_explicit_selection"]
        length(Enum.uniq_by(selected, & &1.name)) != length(selected) -> ["name_collision"]
        true -> []
      end
      evidence = Map.new(obs, fn
        {key, list} when key in ["symbols", "failures"] and is_list(list) -> {key, Enum.sort(list)}
        pair -> pair
      end)
      report = %{module: mod, language: to_string(lang), mode: to_string(mode),
        coverage: Map.get(obs, "coverage", "supplied_inventory"), entries: entries, blockers: blockers,
        resolution: Map.get(obs, "resolution", "unverified"),
        evidence_id: digest({evidence, rows}), docs_id: digest(Enum.map(rows, &{&1.route, &1.doc})),
        operations_id: digest(Enum.map(selected, &Map.take(&1.operation, [:operation_id, :interface_id])))}
      {:ok, %{module: mod, report: report}}
    else
      false -> {:error, :invalid_namespace}
      error -> error
    end
  end
  defp library(_, _), do: {:error, :invalid_library}

  defp rules(lib, rows, mode) do
    routes = MapSet.new(rows, & &1.route)
    include = if mode == :preferred, do: Map.get(lib, :preferred, :auto), else: :auto
    exclude = Map.get(lib, :exclude, [])
    valid = fn xs -> is_list(xs) and length(xs) == length(Enum.uniq(xs)) and
                      Enum.all?(xs, &MapSet.member?(routes, &1)) end
    if valid.(exclude) and (include == :auto or
         (valid.(include) and MapSet.disjoint?(MapSet.new(include), MapSet.new(exclude)))) do
      {:ok, %{mode: mode, include: include, exclude: exclude}}
    else
      {:error, :invalid_selection_rules}
    end
  end

  defp decide(row, rules, mod) do
    requested = rules.include != :auto and row.route in rules.include
    {status, reason} = cond do
      row.reason != nil -> {if(requested, do: "blocked", else: "unsupported"), row.reason}
      row.route in rules.exclude -> {"excluded", "consumer"}
      requested -> {"selected", "consumer"}
      rules.mode == :full -> {"selected", "supported"}
      rules.include == :auto and row.root -> {"selected", "public_root"}
      true -> {"omitted", "outside_preferred"}
    end
    name = row.selection.name
    operation = if status == "selected" do
      Map.merge(row.form, %{namespace: mod, name: name, route: row.route,
        execution: "unary", cancellation: "no_rollback", limits: "core_value",
        errors: "snakepit_outcome", provenance_ref: digest(row.provenance)})
    end
    %{route: row.route, name: name, status: status, reason: reason, operation: operation,
      evidence_ref: digest(row.provenance)}
  end

  defp emit(_, %{blockers: [_ | _] = blockers}, _), do: {:error, {:review_required, blockers}}
  defp emit(%{language: lang, module: mod, observation: obs}, report, id) do
    ops = for %{status: "selected", operation: op} <- report.entries, do: op
    selected = for op <- ops do
      case lang do
        :python -> %{module: op.namespace, identity: op.route, name: op.name}
        :rust -> %{path: op.route, name: op.name}
      end
    end
    opts = if lang == :rust, do: [module: mod], else: [namespace: mod]
    with {:ok, build} <- Bindings.generate(lang, obs, selected, opts) do
      expected = Map.new(ops, &{&1.operation_id, &1.interface_id})
      if expected == build.interfaces do
        info = Map.merge(report, %{generation_id: build.generation_id, interfaces: expected, plan_id: id})
        {:ok, Map.put(build, :report, info)}
      else
        {:error, :emitter_contract_mismatch}
      end
    end
  end

  defp digest(term) do
    :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
