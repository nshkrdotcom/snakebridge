defmodule SnakeBridge.LaunchTest do
  use ExUnit.Case, async: true
  alias SnakeBridge.Launch
  alias Snakepit.Core.Error

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "sb-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      )

    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{tmp_dir: dir}
  end

  defmodule Recorder do
    def launch(profile, %{owner: owner}) do
      send(owner, {:acquire, profile})
      {:error, Error.new(:provider_evidence)}
    end
  end

  defp handler_policy,
    do: %{
      "allowed_access_profiles" => ["contract_bound"],
      "capabilities" => %{"copied" => true, "serial" => true, "scoped_buffer" => true},
      "supported_limits" => %{
        "frame_bytes" => 8_388_608,
        "wire_nodes" => 131_072,
        "wire_depth" => 112,
        "metadata_field_bytes" => 1_048_576,
        "metadata_total_bytes" => 2_097_152,
        "value_nodes" => 10000,
        "value_bytes" => 1_048_576,
        "value_depth" => 32,
        "argument_slots" => 64,
        "payload_handles" => 64,
        "live_handles" => 32,
        "scopes" => 1,
        "release_batch_handles" => 32
      },
      "configured_hard_ms" => 86_400_000,
      "session_principal_policy_ref" => "foundation-fixture"
    }

  defp start_direct(opts),
    do:
      SnakeBridge.Direct.start_link(
        Keyword.put_new(opts, :principal, %{
          "kind" => "local_host",
          "subject" => "application",
          "tenant" => nil,
          "delegation_id" => nil
        })
      )

  defp sha(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  defp prepared(root) do
    executable = System.find_executable("elixir") |> Path.expand()
    h = String.duplicate("a", 64)

    entries = [
      %{
        "name" => "echo",
        "language" => "rust",
        "library" => "fixture",
        "symbol" => "echo",
        "parameters" => [
          %{
            "name" => "value",
            "type" => "string",
            "required" => true,
            "nullable" => false,
            "mode" => "copy",
            "kind" => "positional_only",
            "passing" => "positional"
          }
        ],
        "output" => "string",
        "source_sha256" => h,
        "binding_id" => h,
        "ref" => %{"interface_hash" => h, "operation_id" => h}
      }
    ]

    exports = JSON.encode!(entries)
    wrapper = "defmodule Prepared do\nend\n"

    manifest = %{
      "schema" => 3,
      "contracts" => %{
        "guest_message" => 4,
        "value_encoding" => "pg3/1",
        "handler_abi" => "snakepit.handler/2",
        "binding_abi" => "snakebridge.owned/3"
      },
      "provenance" => %{
        "plan_id" => "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "plan_schema" => "snakebridge.surface/3",
        "compiler_id" => "snakebridge.compiler/5",
        "pit_guest_sdk_version" => "0.15.0",
        "bridge_guest_sdk_version" => "0.19.0"
      },
      "handler" => handler_policy(),
      "language" => "rust",
      "target" => to_string(:erlang.system_info(:system_architecture)),
      "files" => %{"exports.json" => sha(exports), "wrapper.ex" => sha(wrapper)},
      "executable_sha256" => sha(File.read!(executable)),
      "environment" => %{}
    }

    bytes = JSON.encode!(manifest)
    pin = sha(bytes)
    dir = Path.join(root, pin)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "exports.json"), exports)
    File.write!(Path.join(dir, "wrapper.ex"), wrapper)
    File.write!(Path.join(dir, "manifest.json"), bytes)

    binding = %{
      "manifest_sha256" => pin,
      "launcher" => executable,
      "pyvenv_cfg" => nil,
      "guest_transport" => Path.join(root, "transport.json")
    }

    File.write!(
      Path.join(root, "transport.json"),
      JSON.encode!(%{
        "kind" => "managed",
        "bootstrap" => true,
        "qualified_linked_custody" => true,
        "principal_policies" => %{
          "foundation-fixture" => %{
            "kind" => "local_host",
            "subject" => "application",
            "tenant" => nil,
            "delegation_id" => nil
          }
        }
      })
    )

    File.mkdir_p!(Path.join(root, "bindings"))
    File.write!(Path.join([root, "bindings", pin <> ".json"]), JSON.encode!(binding))
    File.write!(Path.join(root, "rust.pin"), pin)
    {:ok, profile} = Launch.profile(root, "rust", sha(exports))
    {profile, manifest, binding}
  end

  defp prepared_python(root) do
    {base, manifest, _} = prepared(root)
    installation = Path.join(root, "environment")
    windows = match?({:win32, _}, :os.type())

    launcher =
      Path.join([
        installation,
        if(windows, do: "Scripts", else: "bin"),
        if(windows, do: "python.exe", else: "python")
      ])

    home = Path.join(root, "base")
    File.mkdir_p!(Path.dirname(launcher))
    File.mkdir_p!(home)
    executable = File.read!(System.find_executable("elixir"))
    File.write!(launcher, executable)
    File.chmod!(launcher, 0o755)
    File.write!(Path.join(home, "python.exe"), executable)
    File.chmod!(Path.join(home, "python.exe"), 0o755)
    cfg = Path.join(installation, "pyvenv.cfg")
    config = "home\t=\t" <> home <> "\r\n"
    File.write!(cfg, config)

    roots =
      Map.new(~w(snakebridge_guest snakepit_guest), fn package ->
        path = Path.join([installation, "lib", "site-packages", package])
        File.mkdir_p!(path)
        File.write!(Path.join(path, "__init__.py"), "# installed source\n")
        {package, path}
      end)

    entries = File.read!(base.exports) |> JSON.decode!()
    exports = JSON.encode!(Enum.map(entries, &Map.put(&1, "language", "python")))
    files = %{manifest["files"] | "exports.json" => sha(exports)}

    environment =
      Map.new(roots, fn {name, _} -> {name <> "/__init__.py", sha("# installed source\n")} end)

    manifest = %{
      manifest
      | "language" => "python",
        "files" => files,
        "environment" => %{"site" => "lib/site-packages", "files" => environment},
        "executable_sha256" => sha(executable)
    }

    bytes = JSON.encode!(manifest)
    pin = sha(bytes)
    dir = Path.join(root, pin)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "manifest.json"), bytes)
    File.write!(Path.join(dir, "exports.json"), exports)
    File.cp!(Path.join(Path.dirname(base.manifest), "wrapper.ex"), Path.join(dir, "wrapper.ex"))

    binding = %{
      "manifest_sha256" => pin,
      "launcher" => launcher,
      "guest_transport" => Path.join(root, "transport.json"),
      "pyvenv_cfg" => %{"path" => cfg, "sha256" => sha(config)}
    }

    binding_path = Path.join([root, "bindings", pin <> ".json"])
    File.write!(binding_path, JSON.encode!(binding))

    profile = %{
      language: "python",
      digest: sha(exports),
      manifest: Path.join(dir, "manifest.json"),
      manifest_sha256: pin,
      exports: Path.join(dir, "exports.json"),
      binding: {:local, binding_path}
    }

    {profile, manifest, binding}
  end

  test "all Python sources, actual program and local config are verified without importing", %{
    tmp_dir: root
  } do
    {p, _, binding} = prepared_python(root)
    assert {:ok, resolved} = Launch.resolve(p)

    assert ["-I", "-B", "-S", "-c", _bootstrap, "lib/site-packages", manifest, pin, transport] =
             resolved.argv

    assert {manifest, pin, transport} ==
             {p.manifest, p.manifest_sha256, binding["guest_transport"]}

    if match?({:win32, _}, :os.type()) do
      assert resolved.env == %{"__PYVENV_LAUNCHER__" => binding["launcher"]}
      refute resolved.executable == binding["launcher"]
      {:local, file} = p.binding
      cfg = update_in(binding["pyvenv_cfg"]["path"], &String.replace(&1, "/", "\\"))
      File.write!(file, JSON.encode!(cfg))
      assert {:ok, ^resolved} = Launch.resolve(p)
      File.write!(file, JSON.encode!(binding))
    else
      assert resolved.env == %{}
      assert resolved.executable == binding["launcher"]
    end

    site = Path.join(Path.dirname(binding["pyvenv_cfg"]["path"]), "lib/site-packages")
    root = Path.join(site, "snakebridge_guest")

    for name <- ["dependency.so", "sitecustomize.py", "extra.pth", "dependency.pyc"] do
      file = Path.join(site, name)
      File.write!(file, "unexpected loadable file")
      assert {:error, %{code: :artifact_mismatch}} = Launch.resolve(p)
      File.rm!(file)
    end

    extra = Path.join(root, "extra.py")
    File.write!(extra, "# unexpected source")
    assert {:error, %{code: :artifact_mismatch}} = Launch.resolve(p)
    File.rm!(extra)
    source = Path.join(root, "__init__.py")
    original = File.read!(source)
    File.write!(source, "# different source")
    assert {:error, %{code: :artifact_mismatch}} = Launch.resolve(p)
    File.rm!(source)
    assert {:error, %{code: :artifact_mismatch}} = Launch.resolve(p)
    File.write!(source, original)
    cfg = binding["pyvenv_cfg"]["path"]
    original_cfg = File.read!(cfg)
    File.write!(cfg, original_cfg <> "extra = changed\n")
    assert {:error, %{code: :artifact_mismatch}} = Launch.resolve(p)
    File.write!(cfg, original_cfg)
    File.write!(resolved.executable, "changed interpreter")
    assert {:error, %{code: :artifact_mismatch}} = Launch.resolve(p)
  end

  test "host approval is independent of the local selector", %{tmp_dir: root} do
    {p, _, _} = prepared(root)
    assert {:ok, ^p} = Launch.profile(root, "rust", p.digest, p.manifest_sha256)

    assert {:error, %{code: :invalid_profile}} =
             Launch.profile(root, "rust", p.digest, sha("another release"))
  end

  test "closed export table rejects duplicates, unsupported ownership and malformed identities",
       %{tmp_dir: root} do
    {p, manifest, _} = prepared(root)
    [row] = File.read!(p.exports) |> JSON.decode!()

    for entries <- [
          [],
          [row, row],
          [Map.put(row, "extra", true)],
          [
            %{
              row
              | "parameters" => [%{"name" => "value", "required" => true, "type" => "handle"}],
                "output" => "handle"
            }
          ],
          [%{row | "binding_id" => "not-a-digest"}],
          [put_in(row, ["ref", "operation_id"], "invalid")]
        ] do
      exports = JSON.encode!(entries)
      bytes = JSON.encode!(put_in(manifest, ["files", "exports.json"], sha(exports)))
      File.write!(p.exports, exports)
      File.write!(p.manifest, bytes)

      changed = %{
        p
        | digest: sha(exports),
          manifest_sha256: sha(bytes),
          binding:
            {:remote, %{manifest: "/target/manifest.json", transport: "/target/transport.json"}}
      }

      assert {:error, %{code: :invalid_exports}} = Launch.resolve(changed)
    end
  end

  test "manifest pin owns deployment and exports digest owns release", %{tmp_dir: root} do
    {p, _, _} = prepared(root)
    assert {:ok, resolved} = Launch.resolve(p)
    assert resolved.deployment == p.manifest_sha256
    assert resolved.release == p.digest
    assert resolved.argv == [p.manifest, p.manifest_sha256, Path.join(root, "transport.json")]
    assert resolved.language == "rust"

    assert {:error, %{code: :provider_evidence}} =
             start_direct(
               profile: p,
               custody: %{provider: Recorder, owner: self()},
               id: String.duplicate("x", 256)
             )

    assert_received {:acquire, %{digest: pin, release: release}}
    assert pin == p.manifest_sha256 and release == p.digest
  end

  test "missing and tampered artifacts fail before acquisition with typed errors", %{
    tmp_dir: root
  } do
    {p, _, _} = prepared(root)
    assert {:error, %{code: :invalid_profile}} = Launch.resolve(Map.put(p, :executable, "old"))
    assert {:error, %{code: :invalid_profile}} = Launch.resolve(%{p | digest: "bad"})

    assert {:error, %{code: :artifact_mismatch}} =
             Launch.resolve(%{p | manifest_sha256: String.duplicate("b", 64)})

    File.write!(Path.join(Path.dirname(p.manifest), "wrapper.ex"), "changed")
    assert {:error, %{code: :artifact_mismatch}} = Launch.resolve(p)
    File.rm!(p.manifest)
    assert {:error, %{code: :artifact_missing}} = Launch.resolve(p)

    assert {:error, %{code: :artifact_missing}} =
             start_direct(
               profile: p,
               custody: %{provider: Recorder, owner: self()}
             )

    refute_received {:acquire, _}
  end

  test "local binding is mandatory and exact", %{tmp_dir: root} do
    {p, _, binding} = prepared(root)
    {:local, file} = p.binding
    File.write!(file, JSON.encode!(Map.put(binding, "old", true)))
    assert {:error, %{code: :invalid_environment}} = Launch.resolve(p)
    File.write!(file, JSON.encode!(%{binding | "launcher" => "relative"}))
    assert {:error, %{code: :invalid_environment}} = Launch.resolve(p)
    File.write!(file, JSON.encode!(%{binding | "launcher" => Path.join(root, "missing-program")}))
    assert {:error, %{code: :invalid_environment}} = Launch.resolve(p)
    File.rm!(file)
    assert {:error, %{code: :artifact_missing}} = Launch.resolve(p)
  end

  test "remote resolution uses target evidence without local installation lookup", %{
    tmp_dir: root
  } do
    {p, manifest, _} = prepared(root)
    bytes = JSON.encode!(%{manifest | "target" => "other-supported-target"})
    File.write!(p.manifest, bytes)

    remote = %{
      p
      | manifest_sha256: sha(bytes),
        binding:
          {:remote,
           %{manifest: "C:\\prepared\\manifest.json", transport: "C:\\prepared\\transport.json"}}
    }

    assert {:ok, %{executable: nil, env: %{}, deployment: pin}} = Launch.resolve(remote)
    assert pin == sha(bytes)

    assert {:ok, _} =
             Launch.resolve(%{
               remote
               | binding:
                   {:remote,
                    %{manifest: "/target/manifest.json", transport: "/target/transport.json"}}
             })

    assert {:ok, _} =
             Launch.resolve(%{
               remote
               | binding:
                   {:remote,
                    %{
                      manifest: "\\\\host\\share\\manifest.json",
                      transport: "\\\\host\\share\\transport.json"
                    }}
             })

    assert {:error, %{code: :unsupported_target}} = Launch.resolve(%{remote | binding: p.binding})

    assert {:error, %{code: :provider_evidence}} =
             start_direct(profile: remote, custody: %{provider: Recorder, owner: self()})

    assert_received {:acquire, %{exe: nil, argv: [manifest_path, ^pin, transport_path]}}

    assert manifest_path == "C:\\prepared\\manifest.json" and
             transport_path == "C:\\prepared\\transport.json"

    custody = %{provider: Recorder, owner: self(), profile: "reviewed"}

    assert {:error, %{code: :provider_evidence}} =
             start_direct(profile: remote, custody: custody, channel: :stdio)

    assert_received {:acquire, %{exe: nil, channel: :stdio}}

    for channel <- [:local, {:local, __ENV__.file}] do
      assert {:error, %{code: :invalid_channel}} =
               start_direct(profile: remote, custody: custody, channel: channel)

      refute_received {:acquire, _}
    end
  end

  test "unknown, traversing, duplicate fields and malformed export policy are rejected", %{
    tmp_dir: root
  } do
    {p, manifest, _} = prepared(root)

    for changed <- [
          Map.put(manifest, "launcher", "/old"),
          %{
            manifest
            | "files" => Map.put(manifest["files"], "../outside", String.duplicate("a", 64))
          },
          %{manifest | "environment" => %{"../outside.py" => String.duplicate("a", 64)}},
          %{manifest | "schema" => 1},
          %{manifest | "schema" => 3.0},
          put_in(manifest, ["contracts", "guest_message"], 3),
          Map.delete(manifest, "contracts")
        ] do
      bytes = JSON.encode!(changed)
      File.write!(p.manifest, bytes)

      profile = %{
        p
        | manifest_sha256: sha(bytes),
          binding:
            {:remote, %{manifest: "/target/manifest.json", transport: "/target/transport.json"}}
      }

      assert {:error, %{code: :invalid_manifest}} = Launch.resolve(profile)

      assert {:error, %{code: :invalid_manifest}} =
               start_direct(
                 profile: profile,
                 custody: %{provider: Recorder, owner: self()}
               )

      refute_received {:acquire, _}
    end

    bytes = String.replace(JSON.encode!(manifest), "\"schema\":3", "\"schema\":3,\"schema\":3")
    File.write!(p.manifest, bytes)

    assert {:error, %{code: :invalid_manifest}} =
             Launch.resolve(%{p | manifest_sha256: sha(bytes)})
  end

  test "pyvenv home parser accepts spacing and CRLF and rejects ambiguity" do
    home = Path.dirname(System.find_executable("elixir"))
    assert {:ok, ^home} = Launch.venv_home("home\t=\t" <> home <> "\r\nversion = 3\r\n")
    spaced = home <> " with spaces"
    assert {:ok, ^spaced} = Launch.venv_home(" home = " <> spaced <> " \r\n")
    assert {:error, %{code: :invalid_environment}} = Launch.venv_home("home = relative\n")
    assert {:error, %{code: :invalid_environment}} = Launch.venv_home("home = /a\nhome=/b\n")
    assert {:error, %{code: :invalid_environment}} = Launch.venv_home("home=\n")
    assert {:error, %{code: :invalid_environment}} = Launch.venv_home(<<255>>)
  end

  test "Direct options are exact and Full explicit pool composition remains intentional" do
    for opts <- [
          nil,
          [:bad],
          [profile: %{}, profile: %{}, custody: %{}],
          [profile: %{}, custody: %{}, session_ttl: 1000],
          [profile: %{}, custody: %{provider: nil}],
          [profile: %{}, custody: %{provider: Recorder}, id: <<255>>]
        ] do
      assert {:error, %Error{}} = SnakeBridge.Direct.start_link(opts)
    end

    assert {:error, %{code: :unsupported_profile}} = SnakeBridge.start_link(pool: true)
    assert {:error, %{code: :invalid_profile}} = SnakeBridge.start_link([:bad])
    assert {:error, %{code: :invalid_profile}} = SnakeBridge.start_link(pool: false, pool: false)
  end
end
