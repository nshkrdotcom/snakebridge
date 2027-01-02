defmodule SnakeBridge.Compiler.Deployment do
  @moduledoc "Pure closed deployment policy used by the approved Surface/3 build pipeline."
  @profiles ~w(contract_bound constrained_service trusted_dynamic)
  @limits %{
    "frame_bytes" => 8_388_608,
    "wire_nodes" => 131_072,
    "wire_depth" => 112,
    "metadata_field_bytes" => 1_048_576,
    "metadata_total_bytes" => 2_097_152,
    "value_nodes" => 10_000,
    "value_bytes" => 1_048_576,
    "value_depth" => 32,
    "argument_slots" => 64,
    "payload_handles" => 64,
    "live_handles" => 32,
    "scopes" => 1,
    "release_batch_handles" => 32
  }
  def schema, do: 3
  def plan_schema, do: "snakebridge.surface/3"
  def limits, do: @limits

  def contracts(abi),
    do: %{
      "guest_message" => 4,
      "value_encoding" => "pg3/1",
      "handler_abi" => "snakepit.handler/2",
      "binding_abi" => abi
    }

  def provenance(plan_id),
    do: %{
      "plan_id" => plan_id,
      "plan_schema" => plan_schema(),
      "compiler_id" => SnakeBridge.Compiler.semantic_id(),
      "pit_guest_sdk_version" => "0.15.0",
      "bridge_guest_sdk_version" => "0.19.0"
    }

  def runtime_release(plan_id),
    do:
      :crypto.hash(:sha256, ["snakebridge.runtime-release/1", <<0>>, plan_id])
      |> Base.encode16(case: :lower)

  def hash?(x), do: is_binary(x) and Regex.match?(~r/\A[0-9a-f]{64}\z/, x)
  def generated?(handler), do: handler["allowed_access_profiles"] == ["contract_bound"]

  def policy?(language, abi, handler) when is_map(handler) do
    with true <-
           Enum.sort(Map.keys(handler)) ==
             ~w(allowed_access_profiles capabilities configured_hard_ms session_principal_policy_ref supported_limits),
         [profile] when profile in @profiles <- handler["allowed_access_profiles"],
         true <-
           (language in ["python", "rust"] and abi == "snakebridge.owned/3" and
              profile == "contract_bound") or
             (language == "python" and abi == "snakebridge.python/2"),
         %{"copied" => true, "serial" => true, "scoped_buffer" => resources} = caps <-
           handler["capabilities"],
         true <- is_boolean(resources) and map_size(caps) == 3,
         true <- profile != "constrained_service" or not resources,
         n when is_integer(n) and n > 0 and n <= 86_400_000 <- handler["configured_hard_ms"],
         ref when is_binary(ref) <- handler["session_principal_policy_ref"],
         true <-
           String.valid?(ref) and byte_size(ref) in 1..256 and not String.contains?(ref, <<0>>),
         true <- limits?(handler["supported_limits"], resources, abi) do
      true
    else
      _ -> false
    end
  end

  def policy?(_, _, _), do: false

  defp limits?(limits, resources, abi) when is_map(limits) do
    ceilings =
      if abi == "snakebridge.python/2",
        do: Map.merge(@limits, %{"live_handles" => 1024, "scopes" => 4096}),
        else: @limits

    Enum.sort(Map.keys(limits)) == Enum.sort(Map.keys(ceilings)) and
      Enum.all?(ceilings, fn {key, max} ->
        value = limits[key]

        if key in ~w(live_handles scopes payload_handles) and not resources,
          do: value === 0,
          else: is_integer(value) and value in 1..max
      end)
  end

  defp limits?(_, _, _), do: false

  def runtime_profile?(
        %{
          "profile" => profile,
          "binding_abi" => "snakebridge.python/2",
          "handler" => handler,
          "installed_sources" => sources
        } = value
      ) do
    Enum.sort(Map.keys(value)) == ~w(binding_abi handler installed_sources profile) and
      profile in ~w(trusted_dynamic constrained_service) and
      handler["allowed_access_profiles"] == [profile] and
      policy?("python", "snakebridge.python/2", handler) and
      is_map(sources) and map_size(sources) in 1..4096 and
      (profile != "constrained_service" or Map.has_key?(sources, "snakebridge_application.py")) and
      Enum.all?(sources, fn {path, hash} ->
        is_binary(path) and byte_size(path) in 1..512 and
          not String.contains?(path, ["\\", ":", <<0>>]) and
          Enum.all?(String.split(path, "/"), &(&1 not in ["", ".", ".."])) and hash?(hash)
      end)
  end

  def runtime_profile?(_), do: false
end
