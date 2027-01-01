defmodule SnakeBridge.Foundation.ConsumerHistory do
  @moduledoc "Real public generated consumers over distinct original native guests and catalogs."

  def mixed do
    with_client("python", "consumer-python", fn python, py ->
      with_client("rust", "consumer-rust", fn rust, rs ->
        true = python != rust and py.target != rs.target
        true = apply(PyExample, :digest, []) != apply(RustExample, :digest, [])
        apply(Live, :check, ["python", py])
        apply(Live, :check, ["rust", rs])
        %{status: :rejected} = apply(PyExample, :sqrt_outcome, [rs, 9])
        %{status: :rejected} = apply(RustExample, :square_outcome, [py, 9])
        {:ok, 3.0} = apply(PyExample, :sqrt, [py, 9])
        {:ok, 81} = apply(RustExample, :square, [rs, 9])
        {:ok, py_scope} = SnakeBridge.Runtime.open_scope(py, "mixed-python-owner")
        {:ok, rs_scope} = SnakeBridge.Runtime.open_scope(rs, "mixed-rust-owner")
        py = %{py | scope: py_scope, result_policy: :ref}
        rs = %{rs | scope: rs_scope, result_policy: :ref}

        %{status: :completed, error: nil, value: py_handle} =
          apply(PyExample, :retain_outcome, [py, %Snakepit.Core.Value.Bytes{data: "python"}])

        %{status: :completed, error: nil, value: rs_handle} =
          apply(RustExample, :retain_outcome, [rs, %Snakepit.Core.Value.Bytes{data: "rust"}])

        %{status: :rejected} = apply(PyExample, :size_outcome, [py, rs_handle])
        %{status: :rejected} = apply(RustExample, :size_outcome, [rs, py_handle])
        {:ok, 6} = apply(PyExample, :size, [py, py_handle])
        {:ok, 4} = apply(RustExample, :size, [rs, rs_handle])
        %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(py)
        %{status: :completed, error: nil} = SnakeBridge.Runtime.close_scope(rs)
        %{status: :rejected} = apply(PyExample, :size_outcome, [py, py_handle])
        %{status: :rejected} = apply(RustExample, :size_outcome, [rs, rs_handle])

        %{
          "languages" => ["python", "rust"],
          "catalogs" => [apply(PyExample, :digest, []), apply(RustExample, :digest, [])],
          "cross_catalog" => "rejected",
          "cross_owner_handles" => "rejected",
          "same_session_reuse" => true,
          "scope_close" => "completed"
        }
      end)
    end)
  end

  def pools do
    for language <- ~w(python rust) do
      api = if language == "python", do: PyExample, else: RustExample

      with_client(language, "pool-first-" <> language, fn first, pinned ->
        apply(Live, :check, [language, pinned])
        apply(Live, :resources, [language, pinned])

        with_client(language, "pool-second-" <> language, fn second, _ ->
          members =
            for pid <- [first, second] do
              {:ok, member} = SnakeBridge.Direct.member(pid)
              member
            end

          {:ok, pool} = Snakepit.Pool.start_link(members: members, max_active: 2, max_queue: 2)

          try do
            {:ok, target, executor, options} = Snakepit.Pool.context(pool)

            {:ok, context} =
              SnakeBridge.context(target, executor: executor, executor_options: options)

            %{status: :completed, error: nil, value: a} =
              apply(api, :pressure_outcome, [context, 0])

            %{status: :completed, error: nil, value: b} =
              apply(api, :pressure_outcome, [context, 0])

            true = is_integer(a) and is_integer(b) and a != b
            apply(Live, :check, [language, context])
            apply(Live, :resources, [language, context])
            %{active: 0, queued: 0, unresolved: 0} = Snakepit.Pool.status(pool)
            %{status: :completed, error: nil} = apply(api, :pressure_outcome, [pinned, 0])

            %{
              "language" => language,
              "pool_selected" => true,
              "pool_disabled" => true,
              "actual_guest_processes" => [a, b],
              "active_after_calls" => 0,
              "unresolved_after_calls" => 0,
              "queued_after_calls" => 0
            }
          after
            GenServer.stop(pool)
          end
        end)
      end)
    end
  end

  defp with_client(language, id, run) do
    profile = apply(Live, :profile, [language])

    options =
      apply(FixtureInstallation, :options, [
        [id: id, profile: profile, custody: %{provider: Snakepit.Sub.Binding}]
      ])

    {:error, %{code: :unsupported_profile}} = SnakeBridge.start_link([pool: true] ++ options)
    {:ok, pid} = SnakeBridge.start_link([pool: false] ++ options)

    try do
      :ok = SnakeBridge.await_ready(pid, 10_000)
      {:ok, context} = SnakeBridge.context(pid)
      run.(pid, context)
    catch
      kind, reason ->
        SnakeBridge.stop(pid)
        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      observation ->
        {:ok, proof} = SnakeBridge.stop(pid)
        {:confirmed, containment} = proof.cleanup
        true = containment in [:root, :group, :strong]

        %{
          "observations" => observation,
          "cleanup" => %{"state" => "confirmed", "containment" => to_string(containment)}
        }
    end
  end
end
