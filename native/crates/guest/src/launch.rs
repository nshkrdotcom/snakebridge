//! Closed installed metadata reader. Local transport policy never comes from a call.
use serde::{
    de::{MapAccess, SeqAccess, Visitor},
    Deserialize, Deserializer,
};
use serde_json::{json, Map, Number, Value};
use sha2::{Digest, Sha256};
use snakepit_guest::{GuestDescriptor, Route, TransportConfig};
use snakepit_wire::Result;
use std::{collections::BTreeMap, fmt, fs, io::Read, path::Path};

struct Unique(Value);
impl<'de> Deserialize<'de> for Unique {
    fn deserialize<D: Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Unique;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("bounded unique JSON")
            }
            fn visit_bool<E>(self, v: bool) -> std::result::Result<Unique, E> {
                Ok(Unique(v.into()))
            }
            fn visit_i64<E>(self, v: i64) -> std::result::Result<Unique, E> {
                Ok(Unique(v.into()))
            }
            fn visit_u64<E>(self, v: u64) -> std::result::Result<Unique, E> {
                Ok(Unique(v.into()))
            }
            fn visit_f64<E: serde::de::Error>(self, v: f64) -> std::result::Result<Unique, E> {
                Number::from_f64(v)
                    .map(|n| Unique(n.into()))
                    .ok_or_else(|| E::custom("number"))
            }
            fn visit_str<E: serde::de::Error>(self, v: &str) -> std::result::Result<Unique, E> {
                Ok(Unique(v.into()))
            }
            fn visit_string<E>(self, v: String) -> std::result::Result<Unique, E> {
                Ok(Unique(v.into()))
            }
            fn visit_unit<E>(self) -> std::result::Result<Unique, E> {
                Ok(Unique(Value::Null))
            }
            fn visit_none<E>(self) -> std::result::Result<Unique, E> {
                Ok(Unique(Value::Null))
            }
            fn visit_seq<A: SeqAccess<'de>>(
                self,
                mut a: A,
            ) -> std::result::Result<Unique, A::Error> {
                let mut values = Vec::new();
                while let Some(Unique(value)) = a.next_element()? {
                    if values.len() == 16_384 {
                        return Err(serde::de::Error::custom("array limit"));
                    }
                    values.push(value);
                }
                Ok(Unique(values.into()))
            }
            fn visit_map<A: MapAccess<'de>>(
                self,
                mut a: A,
            ) -> std::result::Result<Unique, A::Error> {
                let mut values = Map::new();
                while let Some(key) = a.next_key::<String>()? {
                    if values.len() == 4096 || values.contains_key(&key) {
                        return Err(serde::de::Error::custom("map limit or duplicate"));
                    }
                    let Unique(value) = a.next_value()?;
                    values.insert(key, value);
                }
                Ok(Unique(values.into()))
            }
        }
        d.deserialize_any(V)
    }
}
fn plain_file(path: &Path, max: usize) -> Result<(fs::File, u64)> {
    if !path.is_absolute()
        || path
            .components()
            .any(|c| matches!(c, std::path::Component::ParentDir))
    {
        return Err("installation path");
    }
    for ancestor in path.ancestors() {
        let meta = fs::symlink_metadata(ancestor).map_err(|_| "installation path")?;
        #[cfg(windows)]
        {
            use std::os::windows::fs::MetadataExt;
            if meta.file_attributes() & 0x400 != 0 {
                return Err("installation reparse point");
            }
        }
        if meta.file_type().is_symlink() || (ancestor != path && !meta.is_dir()) {
            return Err("installation link");
        }
    }
    let meta = fs::symlink_metadata(path).map_err(|_| "installation file")?;
    if !meta.is_file() || meta.len() > max as u64 {
        return Err("installation size/type");
    }
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(target_os = "linux")]
    {
        use std::os::unix::fs::OpenOptionsExt;
        const O_NOFOLLOW: i32 = 0x20000;
        const O_NONBLOCK: i32 = 0x800;
        options.custom_flags(O_NOFOLLOW | O_NONBLOCK);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x00200000;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    let file = options.open(path).map_err(|_| "installation file")?;
    let actual = file.metadata().map_err(|_| "installation metadata")?;
    if !actual.is_file()
        || actual.len() != meta.len()
        || actual.modified().ok() != meta.modified().ok()
    {
        return Err("installation changed");
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if actual.dev() != meta.dev() || actual.ino() != meta.ino() {
            return Err("installation changed");
        }
    }
    Ok((file, meta.len()))
}
fn read(path: &Path, max: usize) -> Result<Vec<u8>> {
    let (mut file, size) = plain_file(path, max)?;
    let mut bytes = vec![0u8; size as usize];
    file.read_exact(&mut bytes)
        .map_err(|_| "installation read")?;
    let mut extra = [0u8; 1];
    if file.read(&mut extra).map_err(|_| "installation read")? != 0 {
        return Err("installation changed");
    }
    Ok(bytes)
}
fn file_hash(path: &Path, max: usize) -> Result<String> {
    let (mut file, size) = plain_file(path, max)?;
    let mut remaining = size;
    let mut buffer = [0u8; 65_536];
    let mut digest = Sha256::new();
    while remaining != 0 {
        let count = (remaining as usize).min(buffer.len());
        file.read_exact(&mut buffer[..count])
            .map_err(|_| "executable read")?;
        digest.update(&buffer[..count]);
        remaining -= count as u64;
    }
    if file.read(&mut buffer[..1]).map_err(|_| "executable read")? != 0 {
        return Err("executable changed");
    }
    Ok(format!("{:x}", digest.finalize()))
}
fn hash(bytes: &[u8]) -> String {
    format!("{:x}", Sha256::digest(bytes))
}
fn unique(bytes: &[u8]) -> Result<Value> {
    serde_json::from_slice::<Unique>(bytes)
        .map(|v| v.0)
        .map_err(|_| "metadata JSON")
}
fn fields(v: &Value, names: &[&str]) -> bool {
    v.as_object()
        .is_some_and(|m| m.len() == names.len() && names.iter().all(|n| m.contains_key(*n)))
}
#[cfg(feature = "tls")]
fn path(v: &Value) -> Result<std::path::PathBuf> {
    let p = std::path::PathBuf::from(v.as_str().ok_or("path")?);
    if !p.is_absolute() {
        Err("absolute path")
    } else {
        Ok(p)
    }
}
fn milliseconds(v: &Value, default: u64, cap: u64) -> Result<u64> {
    let n = if v.is_null() {
        default
    } else {
        v.as_u64().ok_or("milliseconds")?
    };
    if n == 0 || n > cap {
        Err("milliseconds")
    } else {
        Ok(n)
    }
}

pub fn configuration(
    manifest: &Path,
    pin: &str,
    transport: &Path,
    release: &str,
) -> Result<(GuestDescriptor, TransportConfig)> {
    let bytes = read(manifest, 1_048_576)?;
    if hash(&bytes) != pin {
        return Err("deployment pin");
    }
    let m = unique(&bytes)?;
    if !fields(
        &m,
        &[
            "schema",
            "language",
            "target",
            "contracts",
            "provenance",
            "handler",
            "files",
            "executable_sha256",
            "environment",
        ],
    ) || m["schema"].as_u64() != Some(3)
        || m["language"] != "rust"
        || m["environment"] != json!({})
        || m["contracts"]
            != json!({"guest_message":4,"value_encoding":"pg3/1","handler_abi":"snakepit.handler/2","binding_abi":"snakebridge.owned/3"})
    {
        return Err("deployment contracts");
    }
    let p = &m["provenance"];
    if !fields(
        p,
        &[
            "plan_id",
            "plan_schema",
            "compiler_id",
            "pit_guest_sdk_version",
            "bridge_guest_sdk_version",
        ],
    ) || !snakepit_wire::context::digest(&p["plan_id"])
        || p["plan_schema"] != "snakebridge.surface/3"
        || p["compiler_id"] != "snakebridge.compiler/5"
        || p["pit_guest_sdk_version"] != "0.15.0"
        || p["bridge_guest_sdk_version"] != "0.19.0"
    {
        return Err("deployment provenance");
    }
    if !fields(&m["files"], &["exports.json", "wrapper.ex"])
        || m["files"]["exports.json"].as_str() != Some(release)
    {
        return Err("release");
    }
    for name in ["exports.json", "wrapper.ex"] {
        if m["files"][name].as_str()
            != Some(
                hash(&read(
                    &manifest.parent().ok_or("manifest directory")?.join(name),
                    16_777_216,
                )?)
                .as_str(),
            )
        {
            return Err("release file");
        }
    }
    if m["executable_sha256"].as_str()
        != Some(
            file_hash(
                &std::env::current_exe().map_err(|_| "executable")?,
                1_073_741_824,
            )?
            .as_str(),
        )
    {
        return Err("executable changed");
    }
    if !fields(
        &m["handler"],
        &[
            "allowed_access_profiles",
            "capabilities",
            "supported_limits",
            "configured_hard_ms",
            "session_principal_policy_ref",
        ],
    ) || m["handler"]["allowed_access_profiles"] != json!(["contract_bound"])
        || m["handler"]["supported_limits"]["live_handles"]
            .as_u64()
            .is_none_or(|n| n > 32)
        || m["handler"]["supported_limits"]["scopes"]
            .as_u64()
            .is_none_or(|n| n > 1)
    {
        return Err("handler policy");
    }
    let mut descriptor = m["handler"].clone();
    descriptor["release_id"] = release.into();
    descriptor["deployment_sha256"] = pin.into();
    descriptor["codec_version"] = 3.into();
    descriptor["guest_protocol"] = 4.into();
    let descriptor = GuestDescriptor::new(descriptor)?;
    let c = unique(&read(transport, 65_536)?)?;
    let allowed = [
        "kind",
        "role",
        "address",
        "port",
        "peer_name",
        "credentials",
        "expected_peer_leaf_sha256",
        "principal_policies",
        "readiness_ms",
        "cleanup_ms",
        "bootstrap",
        "qualified_linked_custody",
    ];
    if !c
        .as_object()
        .is_some_and(|o| o.keys().all(|k| allowed.contains(&k.as_str())))
    {
        return Err("transport policy");
    }
    let policies: BTreeMap<String, Value> = c["principal_policies"]
        .as_object()
        .ok_or("principal policies")?
        .iter()
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    let policy_ref = m["handler"]["session_principal_policy_ref"]
        .as_str()
        .ok_or("policy")?;
    let mut config = TransportConfig::managed(
        policy_ref.into(),
        policies
            .get(policy_ref)
            .ok_or("missing principal policy")?
            .clone(),
    )?;
    if policies.is_empty()
        || policies.len() > 64
        || policies
            .iter()
            .any(|(k, v)| k.is_empty() || k.len() > 256 || !snakepit_wire::context::principal(v))
    {
        return Err("principal policies");
    }
    config.principal_policies = policies;
    config.readiness_ms = milliseconds(&c["readiness_ms"], 10_000, 10_000)?;
    config.cleanup_ms = milliseconds(&c["cleanup_ms"], 8_000, 8_000)?;
    config.bootstrap = match c.get("bootstrap") {
        None => false,
        Some(v) => v.as_bool().ok_or("bootstrap")?,
    };
    config.qualified_linked_custody = match c.get("qualified_linked_custody") {
        None => false,
        Some(v) => v.as_bool().ok_or("qualified linked custody")?,
    };
    config.route = match c["kind"].as_str() {
        Some("managed") => Route::Managed,
        Some("local") if config.bootstrap => Route::Local,
        #[cfg(feature = "tls")]
        Some("tls") => Route::Tls(tls(&c)?),
        _ => return Err("unsupported transport policy"),
    };
    Ok((descriptor, config))
}

#[cfg(feature = "tls")]
fn tls(c: &Value) -> Result<snakepit_guest::TlsConfig> {
    use snakepit_guest::{TlsConfig, TlsRole};
    let credentials = &c["credentials"];
    if !fields(
        credentials,
        &["certificates_der", "private_key_der", "trust_roots_der"],
    ) {
        return Err("TLS credentials");
    }
    fn chain(v: &Value) -> Result<Vec<Vec<u8>>> {
        let names = v.as_array().ok_or("certificate paths")?;
        if names.is_empty() || names.len() > 16 {
            return Err("certificate count");
        }
        names.iter().map(|p| read(&path(p)?, 65_536)).collect()
    }
    let leaf = match c.get("expected_peer_leaf_sha256") {
        None | Some(Value::Null) => None,
        Some(v) => {
            if !snakepit_wire::context::digest(v) {
                return Err("peer certificate pin");
            }
            let s = v.as_str().ok_or("peer pin")?;
            let mut bytes = [0u8; 32];
            for (i, b) in bytes.iter_mut().enumerate() {
                *b = u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).map_err(|_| "peer pin")?;
            }
            Some(bytes)
        }
    };
    let role = match c["role"].as_str() {
        Some("dial") => TlsRole::Dial,
        Some("accept") if leaf.is_some() => TlsRole::Accept,
        _ => return Err("TLS role/peer pin"),
    };
    Ok(TlsConfig {
        role,
        address: c["address"].as_str().ok_or("numeric address")?.into(),
        port: u16::try_from(c["port"].as_u64().ok_or("port")?).map_err(|_| "port")?,
        peer_name: c["peer_name"].as_str().ok_or("peer identity")?.into(),
        certificates_der: chain(&credentials["certificates_der"])?,
        private_key_der: read(&path(&credentials["private_key_der"])?, 65_536)?,
        trust_roots_der: chain(&credentials["trust_roots_der"])?,
        expected_peer_leaf_sha256: leaf,
    })
}
