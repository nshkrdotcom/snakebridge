use anyhow::{anyhow, bail, Context, Result};
use cargo_metadata::{Metadata, MetadataCommand, Package};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    fs,
    path::{Path, PathBuf},
    process::Command,
};
use trustfall::FieldValue;
use trustfall_rustdoc::{load_rustdoc, VersionedIndex, VersionedRustdocAdapter};

const EXTRA_RUSTDOCFLAGS: &str =
    "-Z unstable-options --document-private-items --document-hidden-items --output-format=json --cap-lints=allow";
const EXTRA_RUSTFLAGS: &str = "--cap-lints=warn -Awarnings";

const IMPORTABLE_QUERY: &str = r#"
{
  Crate {
    item {
      ... on Importable {
        __typename @output
        id @output
        name @output
        docs @output
        item_doc_hidden: doc_hidden @output
        canonical_path @optional {
          cpath: path @output
        }
        importable_path {
          ipath: path @output
          public_api @output
          doc_hidden @output
          deprecated @output
        }
      }
    }
  }
}
"#;

#[derive(Clone, Debug)]
struct ToolchainInfo {
    spec: Option<String>,
    host: String,
    rustc_version: String,
    rustc_vv: String,
    cargo_version: String,
}

#[derive(Clone, Debug)]
struct ArtifactInfo {
    package_id: String,
    rmeta_hash: Option<String>,
}

#[derive(Clone, Debug)]
struct PackageContext {
    portable_id: String,
    package_id: String,
    name: String,
    version: String,
    source: String,
    crate_name: String,
    src_path: PathBuf,
    features: Vec<String>,
    rmeta_hash: Option<String>,
}

#[derive(Clone, Debug)]
struct LoadedCrate {
    pkg: PackageContext,
    raw: Value,
    /// Map (kind_str, canonical_path) -> item id string in raw["index"]
    canon_to_id: HashMap<(String, Vec<String>), String>,
    /// Public importable routes discovered by trustfall_rustdoc VisibilityTracker
    fn_routes: Vec<ImportableEntry>,
    struct_routes: Vec<ImportableEntry>,
    enum_routes: Vec<ImportableEntry>,
}

#[derive(Clone, Debug)]
struct ImportableEntry {
    id: String,
    kind: &'static str,
    canonical_path: Vec<String>,
    importable_path: Vec<String>,
    public_api: bool,
    doc_hidden: bool,
    deprecated: bool,
}

/// Inspect a Cargo manifest + Rust namespace (`crate` or `crate::submod`) using
/// `cargo doc` rustdoc JSON (Option B: host stable + `RUSTC_BOOTSTRAP=1`, or
/// explicit `--toolchain`), `trustfall_rustdoc` `VisibilityTracker`, and
/// `.rmeta` <-> `PackageId` bijection for multi-version & cross-crate re-exports.
pub fn inspect(manifest: &Path, namespace: &str, toolchain: Option<&str>) -> Result<String> {
    let manifest = fs::canonicalize(manifest)
        .with_context(|| format!("cannot canonicalize manifest {}", manifest.display()))?;
    let tc = probe_toolchain(toolchain)?;
    let metadata = load_cargo_metadata(&manifest, &tc)?;
    let segments: Vec<&str> = namespace.split("::").filter(|s| !s.is_empty()).collect();
    if segments.is_empty() {
        bail!("empty Rust namespace");
    }
    let root_alias = segments[0];
    let scope_tail: Vec<String> = segments[1..].iter().map(|s| (*s).to_owned()).collect();

    let target_pkg = resolve_target_package(&metadata, root_alias)?;
    let mut rmeta_map: BTreeMap<PathBuf, ArtifactInfo> = BTreeMap::new();
    let mut crate_cache: HashMap<String, LoadedCrate> = HashMap::new();

    let (json_path, target_rmeta) =
        generate_rustdoc_json(&manifest, &metadata, &target_pkg, &tc, &mut rmeta_map)?;
    let mut root_pkg = target_pkg.clone();
    root_pkg.rmeta_hash = target_rmeta;

    let loaded = load_crate_index(&json_path, root_pkg.clone())?;
    crate_cache.insert(root_pkg.package_id.clone(), loaded.clone());

    let mut items = Vec::new();
    let mut unprojected = Vec::new();
    let mut visited_files: BTreeSet<PathBuf> = BTreeSet::new();
    visited_files.insert(root_pkg.src_path.clone());

    // 1. Local items in the requested namespace (functions, structs/enums + inherent methods)
    collect_namespace_items(
        &loaded,
        &scope_tail,
        &tc,
        root_alias,
        &mut items,
        &mut visited_files,
    );

    // 2. Cross-crate `pub use` re-exports in the requested namespace via `.rmeta` <-> `PackageId` bijection
    collect_external_reexports(
        &manifest,
        &metadata,
        &tc,
        &loaded,
        &scope_tail,
        root_alias,
        &mut rmeta_map,
        &mut crate_cache,
        &mut items,
        &mut unprojected,
        &mut visited_files,
    )?;

    // Deterministic ordering
    items.sort_by(|a, b| {
        let ka = (
            a.get("owner_name").and_then(Value::as_str).unwrap_or(""),
            a.get("name").and_then(Value::as_str).unwrap_or(""),
            a.get("declared_name").and_then(Value::as_str).unwrap_or(""),
        );
        let kb = (
            b.get("owner_name").and_then(Value::as_str).unwrap_or(""),
            b.get("name").and_then(Value::as_str).unwrap_or(""),
            b.get("declared_name").and_then(Value::as_str).unwrap_or(""),
        );
        ka.cmp(&kb)
    });

    // Source file digests (always includes the crate root lib.rs basename)
    let sources = collect_source_hashes(&root_pkg.src_path, &visited_files)?;
    let lock_path = Path::new(metadata.workspace_root.as_str()).join("Cargo.lock");
    let lock_sha = sha256_file(&lock_path)?;
    let manifest_sha = sha256_file(&manifest)?;
    let module_sha = sha256_file(&root_pkg.src_path)?;

    let resolution = json!({
        "package_id": root_pkg.portable_id,
        "package": root_pkg.name,
        "version": root_pkg.version,
        "source": root_pkg.source,
        "crate": root_pkg.crate_name,
        "target": tc.host,
        "toolchain": tc.rustc_vv.trim(),
        "rustc_version": tc.rustc_version,
        "cargo": tc.cargo_version.trim(),
        "profile": "release",
        "features": root_pkg.features,
        "lock_sha256": lock_sha,
        "manifest_sha256": manifest_sha,
        "module_sha256": module_sha,
        "rmeta_hash": root_pkg.rmeta_hash,
    });

    let out = json!({
        "schema": "snakebridge.rust.discovery/2",
        "namespace": namespace,
        "sources": sources,
        "module_conditions": {},
        "resolution": resolution,
        "items": items,
        "unprojected_imports": unprojected,
    });

    Ok(serde_json::to_string(&out)?)
}

/// Inspect an already-generated rustdoc JSON file directly (for fast isolated unit tests).
pub fn inspect_rustdoc_json(json_path: &Path, namespace: &str) -> Result<String> {
    let segments: Vec<&str> = namespace.split("::").filter(|s| !s.is_empty()).collect();
    if segments.is_empty() {
        bail!("empty Rust namespace");
    }
    let root_alias = segments[0];
    let scope_tail: Vec<String> = segments[1..].iter().map(|s| (*s).to_owned()).collect();
    let raw_bytes = fs::read(json_path)?;
    let raw_val: Value = serde_json::from_slice(&raw_bytes)?;
    let crate_version = raw_val
        .get("crate_version")
        .and_then(Value::as_str)
        .unwrap_or("0.0.0")
        .to_owned();
    let pkg = PackageContext {
        portable_id: format!("json+sha256:{}", sha256_bytes(&raw_bytes)),
        package_id: format!(
            "json+file://{}#{}@{}",
            json_path.display(),
            root_alias,
            crate_version
        ),
        name: root_alias.to_owned(),
        version: crate_version,
        source: "json".to_owned(),
        crate_name: root_alias.to_owned(),
        src_path: json_path.to_path_buf(),
        features: vec![],
        rmeta_hash: None,
    };
    let tc = ToolchainInfo {
        spec: None,
        host: "unknown".to_owned(),
        rustc_version: "unknown".to_owned(),
        rustc_vv: "unknown".to_owned(),
        cargo_version: "unknown".to_owned(),
    };
    let loaded = load_crate_index(json_path, pkg)?;
    let mut items = Vec::new();
    let mut visited = BTreeSet::new();
    collect_namespace_items(
        &loaded,
        &scope_tail,
        &tc,
        root_alias,
        &mut items,
        &mut visited,
    );
    let out = json!({
        "schema": "snakebridge.rust.discovery/2",
        "namespace": namespace,
        "items": items,
        "unprojected_imports": [],
    });
    Ok(serde_json::to_string(&out)?)
}

fn probe_toolchain(spec: Option<&str>) -> Result<ToolchainInfo> {
    let mut rustc_cmd = Command::new("rustc");
    rustc_cmd.arg("-vV");
    if let Some(tc) = spec {
        rustc_cmd.env("RUSTUP_TOOLCHAIN", tc);
    }
    let rustc_out = rustc_cmd.output().context("failed to run rustc -vV")?;
    if !rustc_out.status.success() {
        bail!(
            "rustc -vV failed: {}",
            String::from_utf8_lossy(&rustc_out.stderr)
        );
    }
    let rustc_vv = String::from_utf8(rustc_out.stdout)?;
    let host = rustc_vv
        .lines()
        .find_map(|l| l.strip_prefix("host: ").map(str::trim))
        .ok_or_else(|| anyhow!("missing host in rustc -vV"))?
        .to_owned();
    let rustc_version = rustc_vv
        .lines()
        .find_map(|l| l.strip_prefix("release: ").map(str::trim))
        .unwrap_or("unknown")
        .to_owned();

    let mut cargo_cmd = Command::new("cargo");
    cargo_cmd.arg("--version");
    if let Some(tc) = spec {
        cargo_cmd.env("RUSTUP_TOOLCHAIN", tc);
    }
    let cargo_out = cargo_cmd
        .output()
        .context("failed to run cargo --version")?;
    if !cargo_out.status.success() {
        bail!("cargo --version failed");
    }
    let cargo_version = String::from_utf8(cargo_out.stdout)?;

    Ok(ToolchainInfo {
        spec: spec.map(str::to_owned),
        host,
        rustc_version,
        rustc_vv,
        cargo_version,
    })
}

fn load_cargo_metadata(manifest: &Path, tc: &ToolchainInfo) -> Result<Metadata> {
    let mut cmd = MetadataCommand::new();
    cmd.manifest_path(manifest).other_options(vec![
        "--filter-platform".to_owned(),
        tc.host.clone(),
        "--locked".to_owned(),
    ]);
    if let Some(ref spec) = tc.spec {
        cmd.env("RUSTUP_TOOLCHAIN", spec);
    }
    cmd.exec()
        .with_context(|| format!("cargo metadata failed for {}", manifest.display()))
}

fn resolve_target_package(metadata: &Metadata, alias_or_crate: &str) -> Result<PackageContext> {
    let resolve = metadata
        .resolve
        .as_ref()
        .ok_or_else(|| anyhow!("cargo metadata missing resolve graph"))?;
    let root_id = resolve
        .root
        .as_ref()
        .ok_or_else(|| anyhow!("cargo metadata missing root package"))?;

    let root_pkg = metadata
        .packages
        .iter()
        .find(|p| &p.id == root_id)
        .ok_or_else(|| anyhow!("root package not found in metadata"))?;
    let root_node = resolve
        .nodes
        .iter()
        .find(|n| &n.id == root_id)
        .ok_or_else(|| anyhow!("root resolve node not found"))?;

    let mut matches: Vec<PackageContext> = Vec::new();

    // Check root package lib target
    if let Some(target) = root_pkg.targets.iter().find(|t| {
        t.name.replace('-', "_") == alias_or_crate.replace('-', "_")
            && t.kind
                .iter()
                .any(|k| matches!(k.to_string().as_str(), "lib" | "rlib"))
    }) {
        matches.push(build_package_ctx(metadata, root_pkg, target, root_node)?);
    }

    // Check direct normal dependencies (handling renamed deps via dep.name)
    for dep in &root_node.deps {
        let is_normal = dep
            .dep_kinds
            .iter()
            .any(|dk| dk.kind == cargo_metadata::DependencyKind::Normal);
        if !is_normal {
            continue;
        }
        if dep.name.replace('-', "_") != alias_or_crate.replace('-', "_") {
            continue;
        }
        if let Some(pkg) = metadata.packages.iter().find(|p| p.id == dep.pkg) {
            if let Some(node) = resolve.nodes.iter().find(|n| n.id == dep.pkg) {
                if let Some(target) = pkg.targets.iter().find(|t| {
                    t.kind
                        .iter()
                        .any(|k| matches!(k.to_string().as_str(), "lib" | "rlib"))
                }) {
                    matches.push(build_package_ctx(metadata, pkg, target, node)?);
                }
            }
        }
    }

    match matches.len() {
        1 => Ok(matches.into_iter().next().unwrap()),
        0 => bail!("missing normal dependency or root lib target '{alias_or_crate}'"),
        _ => bail!("ambiguous dependency '{alias_or_crate}'"),
    }
}

fn package_ctx_by_id(metadata: &Metadata, package_id: &str) -> Result<PackageContext> {
    let resolve = metadata
        .resolve
        .as_ref()
        .ok_or_else(|| anyhow!("cargo metadata missing resolve graph"))?;
    let pkg = metadata
        .packages
        .iter()
        .find(|p| p.id.repr == package_id)
        .ok_or_else(|| anyhow!("package_id not found in metadata: {package_id}"))?;
    let node = resolve
        .nodes
        .iter()
        .find(|n| n.id.repr == package_id)
        .ok_or_else(|| anyhow!("resolve node not found for {package_id}"))?;
    let target = pkg
        .targets
        .iter()
        .find(|t| {
            t.kind
                .iter()
                .any(|k| matches!(k.to_string().as_str(), "lib" | "rlib"))
        })
        .ok_or_else(|| anyhow!("no lib target for package {package_id}"))?;
    build_package_ctx(metadata, pkg, target, node)
}

fn effective_flags() -> String {
    format!(
        "{} {}",
        std::env::var("RUSTFLAGS").unwrap_or_default(),
        EXTRA_RUSTFLAGS
    )
}

fn standard_trait(loaded: &LoadedCrate, tr: &Value) -> Option<&'static str> {
    let id = json_id_to_string(tr.get("id")?);
    let entry = loaded.raw.get("paths")?.get(id)?;
    let origin = entry["crate_id"].as_u64()?.to_string();
    let name = loaded.raw["external_crates"]
        .get(origin)?
        .get("name")?
        .as_str()?;
    let path = &entry["path"];
    match name {
        "std" if path == &json!(["std", "io", "Write"]) => Some("std::io::Write"),
        "std" if path == &json!(["std", "io", "Read"]) => Some("std::io::Read"),
        "core" if path == &json!(["core", "convert", "AsRef"]) => Some("AsRef"),
        "core" if path == &json!(["core", "convert", "Into"]) => Some("Into"),
        _ => None,
    }
}

fn build_package_ctx(
    metadata: &Metadata,
    pkg: &Package,
    target: &cargo_metadata::Target,
    node: &cargo_metadata::Node,
) -> Result<PackageContext> {
    let mut features: Vec<String> = node.features.iter().map(|f| f.to_string()).collect();
    features.sort();
    let portable_id = if pkg.source.is_some() {
        pkg.id.repr.clone()
    } else {
        let root = metadata.workspace_root.as_std_path().canonicalize()?;
        let dir = pkg
            .manifest_path
            .as_std_path()
            .parent()
            .context("package directory")?
            .canonicalize()?;
        let base = root
            .ancestors()
            .find(|base| dir.starts_with(base))
            .context("local dependency outside workspace volume")?;
        let mut parts = vec![".."; root.strip_prefix(base)?.components().count()];
        parts.extend(
            dir.strip_prefix(base)?
                .iter()
                .map(|part| part.to_str().unwrap()),
        );
        format!("path+{}#{}@{}", parts.join("/"), pkg.name, pkg.version)
    };
    Ok(PackageContext {
        portable_id,
        package_id: pkg.id.repr.clone(),
        name: pkg.name.to_string(),
        version: pkg.version.to_string(),
        source: pkg
            .source
            .as_ref()
            .map(|s| s.repr.clone())
            .unwrap_or_else(|| "path".to_owned()),
        crate_name: target.name.replace('-', "_"),
        src_path: PathBuf::from(target.src_path.as_str()),
        features,
        rmeta_hash: None,
    })
}

fn generate_rustdoc_json(
    manifest: &Path,
    metadata: &Metadata,
    pkg: &PackageContext,
    tc: &ToolchainInfo,
    rmeta_map: &mut BTreeMap<PathBuf, ArtifactInfo>,
) -> Result<(PathBuf, Option<String>)> {
    // Isolate per-(package_id, target, features, rustc) target dir so multi-version crates never collide
    let mut hasher = Sha256::new();
    hasher.update(pkg.package_id.as_bytes());
    hasher.update(b"\0");
    hasher.update(tc.host.as_bytes());
    hasher.update(b"\0");
    hasher.update(pkg.features.join(",").as_bytes());
    hasher.update(b"\0");
    hasher.update(tc.rustc_version.as_bytes());
    let slug = format!("{:x}", hasher.finalize());
    let doc_target_dir = Path::new(metadata.target_directory.as_str())
        .join("snakebridge_doc")
        .join(&slug[..16]);

    let pkg_spec = format!("{}@{}", pkg.name, pkg.version);
    let mut cmd = Command::new("cargo");
    cmd.args([
        "doc",
        "--manifest-path",
        manifest
            .to_str()
            .ok_or_else(|| anyhow!("non-utf8 manifest path"))?,
        "--locked",
        "--no-deps",
        "--lib",
        "--package",
        &pkg_spec,
        "--target",
        &tc.host,
        "--target-dir",
        doc_target_dir
            .to_str()
            .ok_or_else(|| anyhow!("non-utf8 target dir"))?,
        "--message-format=json",
    ]);

    // Option B: use RUSTC_BOOTSTRAP=1 on stable by default; omit if explicit nightly toolchain passed
    let use_bootstrap = !tc
        .spec
        .as_deref()
        .map(|s| s.starts_with("nightly"))
        .unwrap_or(false);
    if use_bootstrap {
        cmd.env("RUSTC_BOOTSTRAP", "1");
    }
    if let Some(ref spec) = tc.spec {
        cmd.env("RUSTUP_TOOLCHAIN", spec);
    }
    cmd.env("RUSTDOCFLAGS", EXTRA_RUSTDOCFLAGS);
    cmd.env_remove("CARGO_ENCODED_RUSTFLAGS")
        .env("RUSTFLAGS", effective_flags());

    let output = cmd
        .output()
        .with_context(|| format!("failed to execute cargo doc for {pkg_spec}"))?;
    if !output.status.success() {
        bail!(
            "cargo doc failed for {pkg_spec} (exit {:?}):\n{}",
            output.status.code(),
            String::from_utf8_lossy(&output.stderr)
        );
    }

    let mut target_rmeta_hash: Option<String> = None;
    let stdout = String::from_utf8_lossy(&output.stdout);
    for line in stdout.lines() {
        let Ok(msg) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        if msg.get("reason").and_then(Value::as_str) != Some("compiler-artifact") {
            continue;
        }
        let Some(pkg_id) = msg.get("package_id").and_then(Value::as_str) else {
            continue;
        };
        if let Some(filenames) = msg.get("filenames").and_then(Value::as_array) {
            for f in filenames.iter().filter_map(Value::as_str) {
                if f.ends_with(".rmeta") {
                    let pb = PathBuf::from(f);
                    let canon = fs::canonicalize(&pb).unwrap_or(pb);
                    let rmeta_hash = extract_rmeta_hash(&canon);
                    if pkg_id == pkg.package_id && rmeta_hash.is_some() {
                        target_rmeta_hash = rmeta_hash.clone();
                    }
                    rmeta_map.insert(
                        canon,
                        ArtifactInfo {
                            package_id: pkg_id.to_owned(),
                            rmeta_hash,
                        },
                    );
                }
            }
        }
    }

    let json_name = format!("{}.json", pkg.crate_name);
    let candidate_target = doc_target_dir.join(&tc.host).join("doc").join(&json_name);
    let candidate_plain = doc_target_dir.join("doc").join(&json_name);
    let json_path = if candidate_target.is_file() {
        candidate_target
    } else if candidate_plain.is_file() {
        candidate_plain
    } else {
        bail!(
            "rustdoc JSON not found at {} or {}",
            candidate_target.display(),
            candidate_plain.display()
        );
    };

    Ok((json_path, target_rmeta_hash))
}

fn extract_rmeta_hash(path: &Path) -> Option<String> {
    let stem = path.file_stem()?.to_str()?;
    let (_, hash) = stem.rsplit_once('-')?;
    if hash.len() == 16 && hash.chars().all(|c| c.is_ascii_hexdigit()) {
        Some(hash.to_owned())
    } else {
        None
    }
}

fn load_crate_index(json_path: &Path, pkg: PackageContext) -> Result<LoadedCrate> {
    // CRITICAL (Phase 1.5 finding): Always pass `None` to `load_rustdoc` unless using a
    // single-dependency placeholder manifest; otherwise `trustfall_rustdoc` attaches wrong features.
    let storage = load_rustdoc(json_path, None).map_err(|e| {
        anyhow!(
            "trustfall_rustdoc failed to load {}: {e}",
            json_path.display()
        )
    })?;
    let index = VersionedIndex::from_storage(&storage);
    let adapter = VersionedRustdocAdapter::new(&index, None)
        .map_err(|e| anyhow!("failed to build VersionedRustdocAdapter: {e}"))?;

    let mut fn_routes = Vec::new();
    let mut struct_routes = Vec::new();
    let mut enum_routes = Vec::new();
    let rows = adapter
        .run_query(IMPORTABLE_QUERY, BTreeMap::<&str, FieldValue>::new())
        .map_err(|e| anyhow!("trustfall query error: {e}"))?;

    for row in rows {
        let kind: &'static str = match field_str(row.get("__typename")).as_deref() {
            Some("Function") => "function",
            Some("Struct") => "struct",
            Some("Enum") => "enum",
            _ => continue,
        };
        let id = field_str(row.get("id")).unwrap_or_default();
        let canonical_path = field_str_list(row.get("cpath"));
        let importable_path = field_str_list(row.get("ipath"));
        let public_api = field_bool(row.get("public_api"));
        let doc_hidden =
            field_bool(row.get("doc_hidden")) || field_bool(row.get("item_doc_hidden"));
        let deprecated = field_bool(row.get("deprecated"));
        let entry = ImportableEntry {
            id,
            kind,
            canonical_path,
            importable_path,
            public_api,
            doc_hidden,
            deprecated,
        };
        match kind {
            "function" => fn_routes.push(entry),
            "struct" => struct_routes.push(entry),
            "enum" => enum_routes.push(entry),
            _ => {}
        }
    }

    let raw_bytes = fs::read(json_path)?;
    let raw: Value = serde_json::from_slice(&raw_bytes)?;

    let mut canon_to_id = HashMap::new();
    if let Some(paths) = raw.get("paths").and_then(Value::as_object) {
        for (id, entry) in paths {
            if entry.get("crate_id").and_then(Value::as_u64) != Some(0) {
                continue;
            }
            let Some(kind) = entry.get("kind").and_then(Value::as_str) else {
                continue;
            };
            let Some(path_arr) = entry.get("path").and_then(Value::as_array) else {
                continue;
            };
            let path: Vec<String> = path_arr
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect();
            canon_to_id.insert((kind.to_owned(), path), id.clone());
        }
    }

    Ok(LoadedCrate {
        pkg,
        raw,
        canon_to_id,
        fn_routes,
        struct_routes,
        enum_routes,
    })
}

fn field_str(v: Option<&FieldValue>) -> Option<String> {
    match v {
        Some(FieldValue::String(s)) => Some(s.to_string()),
        _ => None,
    }
}

fn field_bool(v: Option<&FieldValue>) -> bool {
    matches!(v, Some(FieldValue::Boolean(true)))
}

fn field_str_list(v: Option<&FieldValue>) -> Vec<String> {
    match v {
        Some(FieldValue::List(items)) => items
            .iter()
            .filter_map(|x| match x {
                FieldValue::String(s) => Some(s.to_string()),
                _ => None,
            })
            .collect(),
        _ => vec![],
    }
}

fn collect_namespace_items(
    loaded: &LoadedCrate,
    scope_tail: &[String],
    tc: &ToolchainInfo,
    root_alias: &str,
    items: &mut Vec<Value>,
    visited_files: &mut BTreeSet<PathBuf>,
) {
    let mut expected_prefix = vec![loaded.pkg.crate_name.clone()];
    expected_prefix.extend(scope_tail.iter().cloned());

    // Group all routes by canonical_path for public_routes metadata
    let mut fn_by_canon: HashMap<Vec<String>, Vec<&ImportableEntry>> = HashMap::new();
    for r in &loaded.fn_routes {
        fn_by_canon
            .entry(r.canonical_path.clone())
            .or_default()
            .push(r);
    }

    // Emit free functions directly inside `expected_prefix`
    let mut seen_fn_routes: BTreeSet<Vec<String>> = BTreeSet::new();
    for entry in &loaded.fn_routes {
        if entry.doc_hidden || !entry.public_api {
            continue;
        }
        if entry.importable_path.len() != expected_prefix.len() + 1 {
            continue;
        }
        if entry.importable_path[..expected_prefix.len()] != expected_prefix[..] {
            continue;
        }
        if !seen_fn_routes.insert(entry.importable_path.clone()) {
            continue;
        }
        let public_name = entry.importable_path.last().unwrap().clone();
        let all_routes = fn_by_canon
            .get(&entry.canonical_path)
            .cloned()
            .unwrap_or_default();

        if let Some(fn_json) = loaded.raw.pointer(&format!("/index/{}", entry.id)) {
            record_span_file(fn_json, &loaded.pkg.src_path, visited_files);
            items.push(build_function_item(
                loaded,
                tc,
                root_alias,
                &public_name,
                None,
                None,
                false,
                &[],
                &entry.canonical_path,
                &all_routes,
                entry.deprecated,
                fn_json,
            ));
        }
    }

    // Emit inherent methods of public Structs and Enums directly inside `expected_prefix`
    let mut seen_type_routes: BTreeSet<(String, Vec<String>)> = BTreeSet::new();
    for entry in loaded.struct_routes.iter().chain(loaded.enum_routes.iter()) {
        if entry.doc_hidden || !entry.public_api {
            continue;
        }
        if entry.importable_path.len() != expected_prefix.len() + 1 {
            continue;
        }
        if entry.importable_path[..expected_prefix.len()] != expected_prefix[..] {
            continue;
        }
        if !seen_type_routes.insert((entry.kind.to_owned(), entry.importable_path.clone())) {
            continue;
        }
        let owner_public_name = entry.importable_path.last().unwrap().clone();
        if let Some(type_json) = loaded.raw.pointer(&format!("/index/{}", entry.id)) {
            record_span_file(type_json, &loaded.pkg.src_path, visited_files);
            emit_inherent_methods(
                loaded,
                tc,
                root_alias,
                &owner_public_name,
                &entry.canonical_path,
                entry.kind,
                type_json,
                items,
                visited_files,
            );
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn emit_inherent_methods(
    loaded: &LoadedCrate,
    tc: &ToolchainInfo,
    root_alias: &str,
    owner_public_name: &str,
    owner_canon: &[String],
    owner_kind: &str,
    type_json: &Value,
    items: &mut Vec<Value>,
    visited_files: &mut BTreeSet<PathBuf>,
) {
    let inner_obj = type_json.pointer(&format!("/inner/{owner_kind}"));
    let Some(impl_ids) = inner_obj
        .and_then(|v| v.get("impls"))
        .and_then(Value::as_array)
    else {
        return;
    };

    let owner_type_params = extract_type_param_names(inner_obj.and_then(|v| v.get("generics")));
    let parameterized_owner = !owner_type_params.is_empty();
    let mut emitted_write_all = false;

    for impl_id in impl_ids {
        let impl_id_str = json_id_to_string(impl_id);
        let Some(impl_json) = loaded.raw.pointer(&format!("/index/{impl_id_str}")) else {
            continue;
        };
        let Some(impl_inner) = impl_json.pointer("/inner/impl") else {
            continue;
        };
        if let Some(tr) = impl_inner.get("trait").filter(|t| !t.is_null()) {
            if !emitted_write_all
                && standard_trait(loaded, tr) == Some("std::io::Write")
                && impl_inner["is_negative"] != true
            {
                let mut path = owner_canon.to_vec();
                path.push("write_all".to_owned());
                items.push(build_function_item(
                    loaded,
                    tc,
                    root_alias,
                    "write_all",
                    Some(owner_public_name),
                    Some("std::io::Write"),
                    parameterized_owner,
                    &owner_type_params,
                    &path,
                    &[],
                    false,
                    impl_json,
                ));
                emitted_write_all = true;
            }
            continue;
        }
        let impl_type_params = extract_type_param_names(impl_inner.get("generics"));
        let effective_owner_params = if !impl_type_params.is_empty() {
            impl_type_params
        } else {
            owner_type_params.clone()
        };

        let Some(method_ids) = impl_inner.get("items").and_then(Value::as_array) else {
            continue;
        };
        for mid in method_ids {
            let mid_str = json_id_to_string(mid);
            let Some(m_json) = loaded.raw.pointer(&format!("/index/{mid_str}")) else {
                continue;
            };
            if m_json.get("visibility").and_then(Value::as_str) != Some("public") {
                continue;
            }
            if has_doc_hidden_attr(m_json) {
                continue;
            }
            if m_json.pointer("/inner/function").is_none() {
                continue;
            }
            let Some(m_name) = m_json.get("name").and_then(Value::as_str) else {
                continue;
            };
            let deprecated = !m_json
                .get("deprecation")
                .map(Value::is_null)
                .unwrap_or(true);
            record_span_file(m_json, &loaded.pkg.src_path, visited_files);

            let mut m_canon = owner_canon.to_vec();
            m_canon.push(m_name.to_owned());

            items.push(build_function_item(
                loaded,
                tc,
                root_alias,
                m_name,
                Some(owner_public_name),
                None,
                parameterized_owner,
                &effective_owner_params,
                &m_canon,
                &[],
                deprecated,
                m_json,
            ));
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn collect_external_reexports(
    manifest: &Path,
    metadata: &Metadata,
    tc: &ToolchainInfo,
    loaded: &LoadedCrate,
    scope_tail: &[String],
    root_alias: &str,
    rmeta_map: &mut BTreeMap<PathBuf, ArtifactInfo>,
    crate_cache: &mut HashMap<String, LoadedCrate>,
    items: &mut Vec<Value>,
    unprojected: &mut Vec<Value>,
    visited_files: &mut BTreeSet<PathBuf>,
) -> Result<()> {
    // Navigate rustdoc JSON module tree from `root` through `scope_tail`
    let root_id = json_id_to_string(
        loaded
            .raw
            .get("root")
            .ok_or_else(|| anyhow!("rustdoc JSON missing root"))?,
    );
    let mut mod_id = root_id;
    for (seg_idx, seg) in scope_tail.iter().enumerate() {
        let Some(children) = loaded
            .raw
            .pointer(&format!("/index/{mod_id}/inner/module/items"))
            .and_then(Value::as_array)
        else {
            return Ok(());
        };
        let mut next_mod = None;
        for cid in children {
            let cid_str = json_id_to_string(cid);
            let Some(child) = loaded.raw.pointer(&format!("/index/{cid_str}")) else {
                continue;
            };
            if child.get("name").and_then(Value::as_str) == Some(seg.as_str())
                && child.pointer("/inner/module").is_some()
            {
                next_mod = Some(cid_str);
                break;
            }
            if let Some(u) = child.pointer("/inner/use") {
                if u.get("name").and_then(Value::as_str) == Some(seg.as_str()) {
                    if let Some(tid) = u.get("id").filter(|v| !v.is_null()) {
                        let tid_str = json_id_to_string(tid);
                        if loaded
                            .raw
                            .pointer(&format!("/index/{tid_str}/inner/module"))
                            .is_some()
                        {
                            next_mod = Some(tid_str);
                            break;
                        }
                        // External module-alias re-export (`pub use dep::sub as alias;`)
                        if child.get("visibility").and_then(Value::as_str) == Some("public")
                            && !has_doc_hidden_attr(child)
                        {
                            if let Some(path_entry) = loaded.raw.pointer(&format!("/paths/{tid_str}"))
                            {
                                if path_entry.get("kind").and_then(Value::as_str) == Some("module")
                                {
                                    let crate_id = path_entry
                                        .get("crate_id")
                                        .and_then(Value::as_u64)
                                        .unwrap_or(0);
                                    let target_canon: Vec<String> = path_entry
                                        .get("path")
                                        .and_then(Value::as_array)
                                        .map(|a| {
                                            a.iter()
                                                .filter_map(Value::as_str)
                                                .map(str::to_owned)
                                                .collect()
                                        })
                                        .unwrap_or_default();
                                    let ext_path = loaded
                                        .raw
                                        .pointer(&format!("/external_crates/{crate_id}/path"))
                                        .and_then(Value::as_str)
                                        .map(PathBuf::from);
                                    let artifact = ext_path.as_ref().and_then(|p| {
                                        let canon = fs::canonicalize(p).unwrap_or_else(|_| p.clone());
                                        rmeta_map.get(&canon).cloned()
                                    });
                                    if let Some(art) = artifact {
                                        if !crate_cache.contains_key(&art.package_id) {
                                            let mut ext_pkg =
                                                package_ctx_by_id(metadata, &art.package_id)?;
                                            let (ext_json, ext_rmeta) = generate_rustdoc_json(
                                                manifest, metadata, &ext_pkg, tc, rmeta_map,
                                            )?;
                                            ext_pkg.rmeta_hash =
                                                art.rmeta_hash.clone().or(ext_rmeta);
                                            let ext_loaded =
                                                load_crate_index(&ext_json, ext_pkg)?;
                                            crate_cache.insert(art.package_id.clone(), ext_loaded);
                                        }
                                        let ext_loaded =
                                            crate_cache.get(&art.package_id).unwrap().clone();
                                        let mut ext_scope = if target_canon.len() > 1 {
                                            target_canon[1..].to_vec()
                                        } else {
                                            vec![]
                                        };
                                        ext_scope.extend(scope_tail[seg_idx + 1..].iter().cloned());
                                        collect_namespace_items(
                                            &ext_loaded,
                                            &ext_scope,
                                            tc,
                                            root_alias,
                                            items,
                                            visited_files,
                                        );
                                        return collect_external_reexports(
                                            manifest,
                                            metadata,
                                            tc,
                                            &ext_loaded,
                                            &ext_scope,
                                            root_alias,
                                            rmeta_map,
                                            crate_cache,
                                            items,
                                            unprojected,
                                            visited_files,
                                        );
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        match next_mod {
            Some(id) => mod_id = id,
            None => return Ok(()),
        }
    }

    let Some(children) = loaded
        .raw
        .pointer(&format!("/index/{mod_id}/inner/module/items"))
        .and_then(Value::as_array)
    else {
        return Ok(());
    };

    for cid in children {
        let cid_str = json_id_to_string(cid);
        let Some(child) = loaded.raw.pointer(&format!("/index/{cid_str}")) else {
            continue;
        };
        if child.get("visibility").and_then(Value::as_str) != Some("public") {
            continue;
        }
        if has_doc_hidden_attr(child) {
            continue;
        }
        let Some(use_obj) = child.pointer("/inner/use") else {
            continue;
        };
        let is_glob = use_obj
            .get("is_glob")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let use_name = use_obj
            .get("name")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        let use_source = use_obj
            .get("source")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        let Some(target_id_val) = use_obj.get("id").filter(|v| !v.is_null()) else {
            continue;
        };
        let target_id = json_id_to_string(target_id_val);

        // Local re-exports are already resolved by trustfall_rustdoc VisibilityTracker
        if loaded.raw.pointer(&format!("/index/{target_id}")).is_some() {
            continue;
        }

        // Cross-crate re-export: target is in `paths`, with `crate_id != 0`
        let Some(path_entry) = loaded.raw.pointer(&format!("/paths/{target_id}")) else {
            unprojected.push(json!({
                "name": if is_glob { Value::Null } else { Value::String(use_name) },
                "source": use_source,
                "reason": "unresolved_external_reexport"
            }));
            continue;
        };

        let crate_id = path_entry
            .get("crate_id")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        let kind = path_entry
            .get("kind")
            .and_then(Value::as_str)
            .unwrap_or("unknown");
        let target_canon: Vec<String> = path_entry
            .get("path")
            .and_then(Value::as_array)
            .map(|a| {
                a.iter()
                    .filter_map(Value::as_str)
                    .map(str::to_owned)
                    .collect()
            })
            .unwrap_or_default();

        let ext_path = loaded
            .raw
            .pointer(&format!("/external_crates/{crate_id}/path"))
            .and_then(Value::as_str)
            .map(PathBuf::from);
        let artifact = ext_path.as_ref().and_then(|p| {
            let canon = fs::canonicalize(p).unwrap_or_else(|_| p.clone());
            rmeta_map.get(&canon).cloned()
        });

        let Some(art) = artifact else {
            unprojected.push(json!({
                "name": if is_glob { Value::Null } else { Value::String(use_name) },
                "source": use_source,
                "reason": "external_crate_unavailable"
            }));
            continue;
        };

        // Lazily document and load the external crate into a second trustfall_rustdoc index
        if !crate_cache.contains_key(&art.package_id) {
            let mut ext_pkg = package_ctx_by_id(metadata, &art.package_id)?;
            let (ext_json, ext_rmeta) =
                generate_rustdoc_json(manifest, metadata, &ext_pkg, tc, rmeta_map)?;
            ext_pkg.rmeta_hash = art.rmeta_hash.clone().or(ext_rmeta);
            let ext_loaded = load_crate_index(&ext_json, ext_pkg)?;
            crate_cache.insert(art.package_id.clone(), ext_loaded);
        }

        let ext_loaded = crate_cache.get(&art.package_id).unwrap().clone();
        if is_glob {
            // Glob re-export of an external module: expand its items using the external crate's index
            let ext_scope = if target_canon.len() > 1 {
                target_canon[1..].to_vec()
            } else {
                vec![]
            };
            collect_namespace_items(
                &ext_loaded,
                &ext_scope,
                tc,
                root_alias,
                items,
                visited_files,
            );
            continue;
        }

        match kind {
            "function" => {
                if let Some(ext_id) = ext_loaded
                    .canon_to_id
                    .get(&("function".to_owned(), target_canon.clone()))
                {
                    if let Some(fn_json) = ext_loaded.raw.pointer(&format!("/index/{ext_id}")) {
                        record_span_file(fn_json, &ext_loaded.pkg.src_path, visited_files);
                        let deprecated = !fn_json
                            .get("deprecation")
                            .map(Value::is_null)
                            .unwrap_or(true);
                        items.push(build_function_item(
                            &ext_loaded,
                            tc,
                            root_alias,
                            &use_name,
                            None,
                            None,
                            false,
                            &[],
                            &target_canon,
                            &[],
                            deprecated,
                            fn_json,
                        ));
                    }
                }
            }
            "struct" | "enum" => {
                if let Some(ext_id) = ext_loaded
                    .canon_to_id
                    .get(&(kind.to_owned(), target_canon.clone()))
                {
                    if let Some(type_json) = ext_loaded.raw.pointer(&format!("/index/{ext_id}")) {
                        record_span_file(type_json, &ext_loaded.pkg.src_path, visited_files);
                        emit_inherent_methods(
                            &ext_loaded,
                            tc,
                            root_alias,
                            &use_name,
                            &target_canon,
                            kind,
                            type_json,
                            items,
                            visited_files,
                        );
                    }
                }
            }
            _ => {}
        }
    }

    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn build_function_item(
    loaded: &LoadedCrate,
    tc: &ToolchainInfo,
    root_alias: &str,
    public_name: &str,
    owner_name: Option<&str>,
    impl_trait: Option<&str>,
    parameterized_owner: bool,
    owner_type_params: &[String],
    canonical_path: &[String],
    all_routes: &[&ImportableEntry],
    deprecated: bool,
    fn_json: &Value,
) -> Value {
    let fn_inner = fn_json.pointer("/inner/function").unwrap_or(&Value::Null);
    let sig = fn_inner.get("sig").unwrap_or(&Value::Null);
    let header = fn_inner.get("header").unwrap_or(&Value::Null);
    let generics = fn_inner.get("generics").unwrap_or(&Value::Null);

    let is_unsafe = header
        .get("is_unsafe")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let is_async = header
        .get("is_async")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let abi_non_rust = header
        .get("abi")
        .map(|a| a != &Value::String("Rust".to_owned()))
        .unwrap_or(false);
    let is_c_variadic = sig
        .get("is_c_variadic")
        .and_then(Value::as_bool)
        .unwrap_or(false);

    let method_type_params = extract_type_param_names(Some(generics));
    let auto_monomorph = detect_auto_monomorph(loaded, generics);
    let all_auto_monomorph = !method_type_params.is_empty()
        && method_type_params
            .iter()
            .all(|p| auto_monomorph.contains_key(p));
    let generic = !method_type_params.is_empty() && !all_auto_monomorph;

    let inputs = sig
        .get("inputs")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let output_val = sig.get("output").unwrap_or(&Value::Null);

    let owner_canon: Option<Vec<String>> = if owner_name.is_some() && canonical_path.len() >= 2 {
        Some(canonical_path[..canonical_path.len() - 1].to_vec())
    } else {
        None
    };

    let mut args = Vec::new();
    let mut arg_types_ast = Vec::new();
    let mut receiver: Option<Value> = None;
    let mut has_closure = false;
    let mut has_raw_ptr = false;

    for input in &inputs {
        let Some(pair) = input.as_array() else {
            continue;
        };
        if pair.len() != 2 {
            continue;
        }
        let param_name = pair[0].as_str().unwrap_or("");
        let param_ty = &pair[1];

        if param_name == "self" {
            let recv_info = classify_receiver(param_ty);
            args.push(Value::String("self".to_owned()));
            arg_types_ast.push(json!({"kind": "self", "mode": recv_info["kind"]}));
            receiver = Some(recv_info);
        } else {
            if contains_closure_or_fn_ptr(param_ty) {
                has_closure = true;
            }
            if contains_raw_ptr(param_ty) {
                has_raw_ptr = true;
            }
            if let Some(mono) = resolve_auto_monomorph_arg(loaded, param_ty, &auto_monomorph) {
                arg_types_ast.push(auto_monomorph_ast(&mono));
                args.push(Value::String(mono));
            } else {
                arg_types_ast.push(build_type_ast(
                    loaded,
                    param_ty,
                    owner_type_params,
                    &method_type_params,
                    owner_canon.as_deref(),
                    &auto_monomorph,
                ));
                args.push(render_arg_type(
                    param_ty,
                    owner_type_params,
                    &method_type_params,
                ));
            }
        }
    }

    // A selected standard trait projection is checked by UFCS in the generated crate.
    let (result_str, result_ast) = if impl_trait == Some("std::io::Write") {
        args = vec![json!("self"), json!("&[u8]")];
        arg_types_ast = vec![
            json!({"kind": "self", "mode": "borrow_mut"}),
            auto_monomorph_ast("&[u8]"),
        ];
        receiver = Some(json!({"kind":"borrow_mut"}));
        (
            "Result<(), Error>".to_owned(),
            json!({
                "kind": "resolved_path",
                "crate": "core",
                "path": ["core", "result", "Result"],
                "short": "Result",
                "args": [
                    {"kind": "tuple", "elems": []},
                    {"kind": "resolved_path", "crate": "std", "path": ["std", "io", "Error"], "short": "Error", "args": []}
                ]
            }),
        )
    } else if output_val.is_null() {
        ("()".to_owned(), json!({"kind": "tuple", "elems": []}))
    } else {
        if contains_raw_ptr(output_val) {
            has_raw_ptr = true;
        }
        (
            render_output_type(loaded, output_val),
            build_output_type_ast(
                loaded,
                output_val,
                owner_type_params,
                &method_type_params,
                owner_canon.as_deref(),
                &auto_monomorph,
            ),
        )
    };

    let borrowed_return = !output_val.is_null() && output_borrows_lifetime(loaded, output_val);
    let generic_conversion = detect_generic_conversion(generics, &inputs, output_val);

    let restricted = is_unsafe || is_async || abi_non_rust || is_c_variadic;

    let mut loss_reasons = Vec::new();
    if is_unsafe {
        loss_reasons.push(json!({"reason": "unsafe_fn", "detail": "unsafe Rust function"}));
    }
    if is_async {
        loss_reasons.push(json!({"reason": "async_fn", "detail": "async Rust function"}));
    }
    if abi_non_rust || is_c_variadic {
        loss_reasons.push(json!({"reason": "non_rust_abi", "detail": "extern/variadic ABI"}));
    }
    if deprecated {
        loss_reasons.push(json!({"reason": "deprecated", "detail": "deprecated upstream item"}));
    }
    if has_closure {
        loss_reasons.push(
            json!({"reason": "closure_param", "detail": "Fn/FnMut/FnOnce or fn pointer parameter"}),
        );
    }
    if has_raw_ptr {
        loss_reasons.push(json!({"reason": "raw_pointer", "detail": "raw pointer in signature"}));
    }
    if borrowed_return {
        loss_reasons.push(json!({"reason": "borrowed_return_lifetime", "detail": format!("return type `{result_str}` borrows a lifetime")}));
    }
    if generic && generic_conversion.is_null() {
        loss_reasons.push(json!({"reason": "generic_uninstantiated", "detail": format!("generic params: {}", method_type_params.join(", "))}));
    }
    if owner_name.is_some() {
        loss_reasons.push(json!({"reason": "opaque_receiver", "detail": format!("method on {}", owner_name.unwrap_or(""))}));
    }

    let eligibility = if restricted || has_closure || has_raw_ptr || borrowed_return {
        "unsupported"
    } else if generic || deprecated {
        "needs_declaration"
    } else if owner_name.is_some() {
        "needs_handle"
    } else {
        "direct"
    };

    let doc = fn_json
        .get("docs")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_owned();

    let (declared_in, declared_name) = if canonical_path.len() >= 2 {
        (
            canonical_path[..canonical_path.len() - 1].to_vec(),
            canonical_path.last().cloned().unwrap_or_default(),
        )
    } else {
        (vec![root_alias.to_owned()], public_name.to_owned())
    };

    let public_routes_json: Vec<Value> = if all_routes.is_empty() {
        vec![json!({
            "path": canonical_path.join("::"),
            "public_api": true,
            "doc_hidden": false,
            "deprecated": deprecated
        })]
    } else {
        all_routes
            .iter()
            .map(|r| {
                json!({
                    "path": r.importable_path.join("::"),
                    "public_api": r.public_api,
                    "doc_hidden": r.doc_hidden,
                    "deprecated": r.deprecated
                })
            })
            .collect()
    };

    let rust_identity = json!({
        "package_origin": {
            "package_id": loaded.pkg.portable_id,
            "source": loaded.pkg.source,
            "name": loaded.pkg.name,
            "version": loaded.pkg.version,
        },
        "defining_item": {
            "target_kind": "lib",
            "target_name": loaded.pkg.crate_name,
            "canonical_path": canonical_path,
            "kind": if owner_name.is_some() { "method" } else { "function" },
            "impl_owner": owner_name,
            "impl_trait": impl_trait,
        },
        "build_config": {
            "target_triple": tc.host,
            "features": loaded.pkg.features,
            "rustc_flags_sha256": sha256_bytes(effective_flags().as_bytes()),
            "rustc_version": tc.rustc_version,
        },
        "public_routes": public_routes_json,
        "rmeta_hash": loaded.pkg.rmeta_hash,
    });

    json!({
        "owner": owner_name.map(|_| true),
        "owner_name": owner_name,
        "owner_canon": owner_canon,
        "owner_generics": owner_type_params,
        "impl_trait": impl_trait,
        "parameterized_owner": parameterized_owner,
        "name": public_name,
        "declared_in": declared_in,
        "declared_name": declared_name,
        "args": args,
        "arg_types_ast": arg_types_ast,
        "result": result_str,
        "result_ast": result_ast,
        "generic": generic,
        "generics": method_type_params,
        "auto_monomorph": auto_monomorph,
        "generic_conversion": generic_conversion,
        "receiver": receiver,
        "restricted": restricted,
        "deprecated": deprecated,
        "conditions": [],
        "eligibility": eligibility,
        "loss_reasons": loss_reasons,
        "provenance": if impl_trait.is_some() {"trait_projection"} else {"rustdoc_json"},
        "rust_identity": rust_identity,
        "doc": doc,
    })
}

fn classify_receiver(ty: &Value) -> Value {
    if let Some(br) = ty.get("borrowed_ref") {
        let is_mut = br
            .get("is_mutable")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        json!({"kind": if is_mut { "borrow_mut" } else { "borrow" }})
    } else {
        json!({"kind": "consume"})
    }
}

fn render_arg_type(ty: &Value, owner_params: &[String], method_params: &[String]) -> Value {
    // Unwrap `&T` / `&mut T` when checking whether the inner type is a generic binder
    // (e.g., `DynamicImage::write_to<W>(&self, w: &mut W, format: ImageFormat)`).
    if let Some(g) = unwrap_generic_name(ty) {
        if let Some(idx) = owner_params.iter().position(|p| p == g) {
            return json!({"binder": "owner", "index": idx});
        }
        if let Some(idx) = method_params.iter().position(|p| p == g) {
            return json!({"binder": "method", "index": idx});
        }
    }
    Value::String(render_type_string(ty))
}

fn unwrap_generic_name(ty: &Value) -> Option<&str> {
    if let Some(g) = ty.get("generic").and_then(Value::as_str) {
        return Some(g);
    }
    if let Some(inner) = ty.pointer("/borrowed_ref/type") {
        return inner.get("generic").and_then(Value::as_str);
    }
    None
}

fn resolve_path_info(loaded: &LoadedCrate, rp: &Value) -> (Option<String>, Vec<String>, String) {
    let raw_path = rp.get("path").and_then(Value::as_str).unwrap_or("");
    let raw_short = raw_path.rsplit("::").next().unwrap_or(raw_path).to_owned();
    if let Some(id_val) = rp.get("id") {
        let id_str = json_id_to_string(id_val);
        if let Some(entry) = loaded.raw.pointer(&format!("/paths/{id_str}")) {
            let path: Vec<String> = entry
                .get("path")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(|v| v.as_str().map(str::to_owned))
                        .collect()
                })
                .unwrap_or_default();
            let crate_id = entry.get("crate_id").and_then(Value::as_u64);
            let crate_name = match crate_id {
                Some(0) => Some(loaded.pkg.crate_name.clone()),
                Some(cid) => loaded
                    .raw
                    .pointer(&format!("/external_crates/{cid}/name"))
                    .and_then(Value::as_str)
                    .map(str::to_owned)
                    .or_else(|| path.first().cloned()),
                None => path.first().cloned(),
            };
            if !path.is_empty() {
                let short = path.last().cloned().unwrap_or(raw_short);
                return (crate_name, path, short);
            }
        }
    }
    let segs: Vec<String> = raw_path
        .split("::")
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    let crate_name = if segs.len() >= 2 {
        segs.first().cloned()
    } else {
        None
    };
    (crate_name, segs, raw_short)
}

fn auto_monomorph_ast(spec: &str) -> Value {
    match spec {
        "&[u8]" => json!({"kind": "borrowed_ref", "mutable": false, "lifetime": null, "inner": {"kind": "slice", "inner": {"kind": "primitive", "name": "u8"}}}),
        "&str" => json!({"kind": "borrowed_ref", "mutable": false, "lifetime": null, "inner": {"kind": "primitive", "name": "str"}}),
        "String" => json!({"kind": "resolved_path", "crate": "alloc", "path": ["alloc", "string", "String"], "short": "String", "args": []}),
        "Vec<u8>" => json!({"kind": "resolved_path", "crate": "alloc", "path": ["alloc", "vec", "Vec"], "short": "Vec", "args": [{"kind": "primitive", "name": "u8"}]}),
        prim => json!({"kind": "primitive", "name": prim}),
    }
}

fn owner_self_ast(loaded: &LoadedCrate, owner_canon: &[String], owner_params: &[String]) -> Value {
    let args: Vec<Value> = owner_params
        .iter()
        .enumerate()
        .map(|(i, p)| json!({"kind": "generic", "name": p, "binder": "owner", "index": i}))
        .collect();
    let short = owner_canon.last().cloned().unwrap_or_default();
    let crate_name = owner_canon
        .first()
        .cloned()
        .unwrap_or_else(|| loaded.pkg.crate_name.clone());
    json!({
        "kind": "resolved_path",
        "crate": crate_name,
        "path": owner_canon,
        "short": short,
        "args": args
    })
}

fn build_output_type_ast(
    loaded: &LoadedCrate,
    ty: &Value,
    owner_params: &[String],
    method_params: &[String],
    owner_canon: Option<&[String]>,
    auto: &BTreeMap<String, String>,
) -> Value {
    if let Some(rp) = ty.get("resolved_path") {
        if let Some(id_val) = rp.get("id") {
            let id_str = json_id_to_string(id_val);
            if let Some(alias_ty) = loaded
                .raw
                .pointer(&format!("/index/{id_str}/inner/type_alias/type"))
            {
                if let Some(alias_rp) = alias_ty.get("resolved_path") {
                    let alias_path = alias_rp.get("path").and_then(Value::as_str).unwrap_or("");
                    if alias_path.rsplit("::").next() == Some("Result") {
                        let ok_ast = rp
                            .pointer("/args/angle_bracketed/args/0/type")
                            .map(|t| {
                                build_type_ast(
                                    loaded,
                                    t,
                                    owner_params,
                                    method_params,
                                    owner_canon,
                                    auto,
                                )
                            })
                            .unwrap_or_else(|| json!({"kind": "tuple", "elems": []}));
                        let err_ast = rp
                            .pointer("/args/angle_bracketed/args/1/type")
                            .or_else(|| alias_rp.pointer("/args/angle_bracketed/args/1/type"))
                            .map(|t| {
                                build_type_ast(
                                    loaded,
                                    t,
                                    owner_params,
                                    method_params,
                                    owner_canon,
                                    auto,
                                )
                            })
                            .unwrap_or_else(|| {
                                json!({"kind": "resolved_path", "crate": null, "path": ["Error"], "short": "Error", "args": []})
                            });
                        return json!({
                            "kind": "resolved_path",
                            "crate": "core",
                            "path": ["core", "result", "Result"],
                            "short": "Result",
                            "args": [ok_ast, err_ast]
                        });
                    }
                }
            }
        }
    }
    build_type_ast(loaded, ty, owner_params, method_params, owner_canon, auto)
}

fn build_type_ast(
    loaded: &LoadedCrate,
    ty: &Value,
    owner_params: &[String],
    method_params: &[String],
    owner_canon: Option<&[String]>,
    auto: &BTreeMap<String, String>,
) -> Value {
    if let Some(p) = ty.get("primitive").and_then(Value::as_str) {
        return json!({"kind": "primitive", "name": p});
    }
    if let Some(g) = ty.get("generic").and_then(Value::as_str) {
        if g == "Self" {
            if let Some(oc) = owner_canon {
                return owner_self_ast(loaded, oc, owner_params);
            }
        }
        if let Some(mono) = auto.get(g) {
            return auto_monomorph_ast(mono);
        }
        if let Some(idx) = owner_params.iter().position(|p| p == g) {
            return json!({"kind": "generic", "name": g, "binder": "owner", "index": idx});
        }
        if let Some(idx) = method_params.iter().position(|p| p == g) {
            return json!({"kind": "generic", "name": g, "binder": "method", "index": idx});
        }
        return json!({"kind": "generic", "name": g, "binder": null, "index": null});
    }
    if let Some(br) = ty.get("borrowed_ref") {
        let is_mut = br
            .get("is_mutable")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let lifetime = br.get("lifetime").and_then(Value::as_str);
        let inner = br
            .get("type")
            .map(|t| build_type_ast(loaded, t, owner_params, method_params, owner_canon, auto))
            .unwrap_or_else(|| json!({"kind": "unsupported", "reason": "missing_ref_inner"}));
        return json!({
            "kind": "borrowed_ref",
            "mutable": is_mut,
            "lifetime": lifetime,
            "inner": inner
        });
    }
    if let Some(slice_inner) = ty.get("slice") {
        return json!({
            "kind": "slice",
            "inner": build_type_ast(loaded, slice_inner, owner_params, method_params, owner_canon, auto)
        });
    }
    if let Some(tup) = ty.get("tuple").and_then(Value::as_array) {
        let elems: Vec<Value> = tup
            .iter()
            .map(|t| build_type_ast(loaded, t, owner_params, method_params, owner_canon, auto))
            .collect();
        return json!({"kind": "tuple", "elems": elems});
    }
    if let Some(rp) = ty.get("resolved_path") {
        let (crate_name, path, short) = resolve_path_info(loaded, rp);
        let mut args = Vec::new();
        if let Some(list) = rp
            .pointer("/args/angle_bracketed/args")
            .and_then(Value::as_array)
        {
            for item in list {
                if let Some(t) = item.get("type") {
                    args.push(build_type_ast(
                        loaded,
                        t,
                        owner_params,
                        method_params,
                        owner_canon,
                        auto,
                    ));
                } else if let Some(c) = item.get("const") {
                    let expr = c
                        .get("expr")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .trim();
                    let val = c.get("value").and_then(Value::as_str).map(str::trim);
                    if let Some(idx) = owner_params.iter().position(|p| p == expr) {
                        args.push(json!({"kind": "generic", "name": expr, "binder": "owner", "index": idx, "is_const": true}));
                    } else if let Some(idx) = method_params.iter().position(|p| p == expr) {
                        args.push(json!({"kind": "generic", "name": expr, "binder": "method", "index": idx, "is_const": true}));
                    } else {
                        let rendered = val.filter(|v| !v.is_empty()).unwrap_or(expr);
                        args.push(json!({"kind": "const", "expr": rendered}));
                    }
                }
            }
        }
        return json!({
            "kind": "resolved_path",
            "crate": crate_name,
            "path": path,
            "short": short,
            "args": args
        });
    }
    if let Some(bs) = ty.get("impl_trait").and_then(Value::as_array) {
        let refs: Vec<&Value> = bs.iter().collect();
        if let Some(mono) = resolve_bounds_to_concrete(loaded, &refs) {
            return auto_monomorph_ast(&mono);
        }
        return json!({"kind": "unsupported", "reason": "impl_trait"});
    }
    if ty.get("raw_pointer").is_some() {
        return json!({"kind": "unsupported", "reason": "raw_pointer"});
    }
    if ty.get("function_pointer").is_some() {
        return json!({"kind": "unsupported", "reason": "fn_pointer"});
    }
    if ty.get("dyn_trait").is_some() {
        return json!({"kind": "unsupported", "reason": "dyn_trait"});
    }
    if ty.get("qualified_path").is_some() {
        return json!({"kind": "unsupported", "reason": "qualified_path"});
    }
    if ty.get("array").is_some() {
        return json!({"kind": "unsupported", "reason": "array"});
    }
    json!({"kind": "unsupported", "reason": "unknown"})
}

fn render_type_string(ty: &Value) -> String {
    if let Some(p) = ty.get("primitive").and_then(Value::as_str) {
        return p.to_owned();
    }
    if let Some(g) = ty.get("generic").and_then(Value::as_str) {
        return g.to_owned();
    }
    if let Some(br) = ty.get("borrowed_ref") {
        let is_mut = br
            .get("is_mutable")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let is_static = br.get("lifetime").and_then(Value::as_str) == Some("'static");
        let inner = br.get("type").map(render_type_string).unwrap_or_default();
        return match (is_mut, is_static) {
            (true, true) => format!("&'static mut {inner}"),
            (true, false) => format!("&mut {inner}"),
            (false, true) => format!("&'static {inner}"),
            (false, false) => format!("&{inner}"),
        };
    }
    if let Some(slice_inner) = ty.get("slice") {
        return format!("[{}]", render_type_string(slice_inner));
    }
    if let Some(arr) = ty.get("array") {
        let inner = arr.get("type").map(render_type_string).unwrap_or_default();
        let len = arr.get("len").and_then(Value::as_str).unwrap_or("_");
        return format!("[{inner};{len}]");
    }
    if let Some(tup) = ty.get("tuple").and_then(Value::as_array) {
        let parts: Vec<String> = tup.iter().map(render_type_string).collect();
        return format!("({})", parts.join(","));
    }
    if let Some(rp) = ty.get("resolved_path") {
        let raw_path = rp.get("path").and_then(Value::as_str).unwrap_or("");
        let short = raw_path.rsplit("::").next().unwrap_or(raw_path);
        let args = render_generic_args(rp.get("args"));
        return format!("{short}{args}");
    }
    if let Some(qp) = ty.get("qualified_path") {
        let name = qp.get("name").and_then(Value::as_str).unwrap_or("");
        let self_ty = qp
            .get("self_type")
            .map(render_type_string)
            .unwrap_or_default();
        return format!("{self_ty}::{name}");
    }
    if let Some(ptr) = ty.get("raw_pointer") {
        let is_mut = ptr
            .get("is_mutable")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let inner = ptr.get("type").map(render_type_string).unwrap_or_default();
        return if is_mut {
            format!("*mut {inner}")
        } else {
            format!("*const {inner}")
        };
    }
    if ty.get("impl_trait").is_some() {
        return "impl Trait".to_owned();
    }
    if ty.get("dyn_trait").is_some() {
        return "dyn Trait".to_owned();
    }
    if ty.get("function_pointer").is_some() {
        return "fn(...)".to_owned();
    }
    "unknown".to_owned()
}

fn render_generic_args(args: Option<&Value>) -> String {
    let Some(angle) = args.and_then(|v| v.get("angle_bracketed")) else {
        return String::new();
    };
    let Some(list) = angle.get("args").and_then(Value::as_array) else {
        return String::new();
    };
    let mut rendered = Vec::new();
    for item in list {
        if let Some(t) = item.get("type") {
            rendered.push(render_type_string(t));
        } else if let Some(c) = item.get("const") {
            let expr = c
                .get("value")
                .and_then(Value::as_str)
                .filter(|v| !v.is_empty())
                .or_else(|| c.get("expr").and_then(Value::as_str))
                .unwrap_or("_");
            rendered.push(expr.to_owned());
        } else if let Some(lt) = item.get("lifetime").and_then(Value::as_str) {
            // Omit lifetime args from short owned/Result spelling (matches `Result<T,String>`)
            if lt != "'_" && lt != "'static" && !lt.starts_with('\'') {
                rendered.push(lt.to_owned());
            }
        }
    }
    if rendered.is_empty() {
        String::new()
    } else {
        format!("<{}>", rendered.join(","))
    }
}

fn extract_type_param_names(generics: Option<&Value>) -> Vec<String> {
    let Some(params) = generics
        .and_then(|g| g.get("params"))
        .and_then(Value::as_array)
    else {
        return vec![];
    };
    params
        .iter()
        .filter_map(|p| {
            let kind = p.get("kind")?;
            if kind.get("type").is_some() {
                let is_synth = kind
                    .pointer("/type/is_synthetic")
                    .and_then(Value::as_bool)
                    .unwrap_or(false);
                if is_synth {
                    None
                } else {
                    p.get("name").and_then(Value::as_str).map(str::to_owned)
                }
            } else if kind.get("const").is_some() {
                p.get("name").and_then(Value::as_str).map(str::to_owned)
            } else {
                None
            }
        })
        .collect()
}

/// Detect `serde_json`-style `T: Serialize` (`&T -> Result<String|Vec<u8>>`) and
/// `T: Deserialize` (`&str|&[u8] -> Result<T>`) directly from resolved rustdoc generics.
fn detect_generic_conversion(generics: &Value, inputs: &[Value], output: &Value) -> Value {
    let type_params = extract_type_param_names(Some(generics));
    if type_params.len() != 1 || inputs.len() != 1 {
        return Value::Null;
    }
    let param_name = &type_params[0];
    let bounds = collect_trait_bounds_for_param(generics, param_name);

    let arg_ty = match inputs[0].as_array() {
        Some(pair) if pair.len() == 2 => &pair[1],
        _ => return Value::Null,
    };

    // Output must be `Result<OkTy, ...>` (including single-arg alias `serde_json::Result<OkTy>`)
    let Some(res_rp) = output.get("resolved_path") else {
        return Value::Null;
    };
    let res_path = res_rp.get("path").and_then(Value::as_str).unwrap_or("");
    if res_path.rsplit("::").next() != Some("Result") {
        return Value::Null;
    }
    let ok_ty = res_rp
        .pointer("/args/angle_bracketed/args/0/type")
        .unwrap_or(&Value::Null);
    let ok_str = render_type_string(ok_ty);

    if bounds
        .iter()
        .any(|b| b == "Deserialize" || b == "DeserializeOwned")
        && ok_ty.get("generic").and_then(Value::as_str) == Some(param_name.as_str())
    {
        let arg_str = render_type_string(arg_ty);
        let borrow = match arg_str.as_str() {
            "&str" => "string",
            "&[u8]" => "bytes",
            _ => return Value::Null,
        };
        return json!({
            "bound": "Deserialize",
            "borrow": borrow,
            "result": "parameter"
        });
    }

    if bounds.iter().any(|b| b == "Serialize")
        && arg_ty
            .pointer("/borrowed_ref/type/generic")
            .and_then(Value::as_str)
            == Some(param_name.as_str())
        && (ok_str == "String" || ok_str == "Vec<u8>")
    {
        return json!({
            "bound": "Serialize",
            "borrow": "parameter",
            "result": ok_str
        });
    }

    Value::Null
}

fn collect_trait_bounds_for_param(generics: &Value, param_name: &str) -> Vec<String> {
    let mut bounds = Vec::new();
    if let Some(params) = generics.get("params").and_then(Value::as_array) {
        for p in params {
            if p.get("name").and_then(Value::as_str) == Some(param_name) {
                if let Some(bs) = p.pointer("/kind/type/bounds").and_then(Value::as_array) {
                    push_trait_bound_names(bs, &mut bounds);
                }
            }
        }
    }
    if let Some(preds) = generics.get("where_predicates").and_then(Value::as_array) {
        for pred in preds {
            let Some(bp) = pred.get("bound_predicate") else {
                continue;
            };
            if bp.pointer("/type/generic").and_then(Value::as_str) == Some(param_name) {
                if let Some(bs) = bp.get("bounds").and_then(Value::as_array) {
                    push_trait_bound_names(bs, &mut bounds);
                }
            }
        }
    }
    bounds
}

fn push_trait_bound_names(bs: &[Value], out: &mut Vec<String>) {
    for b in bs {
        if let Some(path) = b.pointer("/trait_bound/trait/path").and_then(Value::as_str) {
            if let Some(short) = path.rsplit("::").next() {
                out.push(short.to_owned());
            }
        }
    }
}

fn render_output_type(loaded: &LoadedCrate, ty: &Value) -> String {
    if let Some(rp) = ty.get("resolved_path") {
        if let Some(id_val) = rp.get("id") {
            let id_str = json_id_to_string(id_val);
            if let Some(alias_ty) = loaded
                .raw
                .pointer(&format!("/index/{id_str}/inner/type_alias/type"))
            {
                if let Some(alias_rp) = alias_ty.get("resolved_path") {
                    let alias_path = alias_rp.get("path").and_then(Value::as_str).unwrap_or("");
                    if alias_path.rsplit("::").next() == Some("Result") {
                        let ok_arg = rp
                            .pointer("/args/angle_bracketed/args/0/type")
                            .map(render_type_string)
                            .unwrap_or_else(|| "()".to_owned());
                        let err_arg = alias_rp
                            .pointer("/args/angle_bracketed/args/1/type")
                            .map(render_type_string)
                            .unwrap_or_else(|| "Error".to_owned());
                        return format!("Result<{ok_arg},{err_arg}>");
                    }
                }
            }
        }
    }
    render_type_string(ty)
}

/// Crubit-style automatic bounded trait monomorphization:
/// `T: AsRef<[u8]> => &[u8]`, `T: AsRef<str> => &str`, `T: Into<U> => U`.
fn detect_auto_monomorph(loaded: &LoadedCrate, generics: &Value) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    let mut all_bounds: BTreeMap<String, Vec<&Value>> = BTreeMap::new();
    if let Some(params) = generics.get("params").and_then(Value::as_array) {
        for p in params {
            if let Some(name) = p.get("name").and_then(Value::as_str) {
                if let Some(bs) = p.pointer("/kind/type/bounds").and_then(Value::as_array) {
                    all_bounds
                        .entry(name.to_owned())
                        .or_default()
                        .extend(bs.iter());
                }
            }
        }
    }
    if let Some(preds) = generics.get("where_predicates").and_then(Value::as_array) {
        for pred in preds {
            if let Some(bp) = pred.get("bound_predicate") {
                if let Some(name) = bp.pointer("/type/generic").and_then(Value::as_str) {
                    if let Some(bs) = bp.get("bounds").and_then(Value::as_array) {
                        all_bounds
                            .entry(name.to_owned())
                            .or_default()
                            .extend(bs.iter());
                    }
                }
            }
        }
    }
    for (param, bs) in all_bounds {
        if let Some(concrete) = resolve_bounds_to_concrete(loaded, &bs) {
            out.insert(param, concrete);
        }
    }
    out
}

fn resolve_bounds_to_concrete(loaded: &LoadedCrate, bounds: &[&Value]) -> Option<String> {
    for b in bounds {
        let Some(tr) = b.pointer("/trait_bound/trait") else {
            continue;
        };
        let Some(short) = standard_trait(loaded, tr) else {
            continue;
        };
        let first_arg = tr
            .pointer("/args/angle_bracketed/args/0/type")
            .map(render_type_string);
        match (short, first_arg.as_deref()) {
            ("AsRef", Some("[u8]")) => return Some("&[u8]".to_owned()),
            ("AsRef", Some("str")) => return Some("&str".to_owned()),
            ("Into", Some(target))
                if matches!(
                    target,
                    "String"
                        | "Vec<u8>"
                        | "bool"
                        | "i8"
                        | "i16"
                        | "i32"
                        | "i64"
                        | "u8"
                        | "u16"
                        | "u32"
                        | "u64"
                        | "isize"
                        | "usize"
                        | "f32"
                        | "f64"
                ) =>
            {
                return Some(target.to_owned())
            }
            _ => {}
        }
    }
    None
}

fn resolve_auto_monomorph_arg(
    loaded: &LoadedCrate,
    ty: &Value,
    auto: &BTreeMap<String, String>,
) -> Option<String> {
    if let Some(g) = ty.get("generic").and_then(Value::as_str) {
        return auto.get(g).cloned();
    }
    if let Some(bs) = ty.get("impl_trait").and_then(Value::as_array) {
        let refs: Vec<&Value> = bs.iter().collect();
        return resolve_bounds_to_concrete(loaded, &refs);
    }
    None
}

/// Check whether a function's returned Ok value borrows a non-'static lifetime.
/// For `Result<Ok, Err>` (including Result type aliases), `Err` is formatted to an
/// owned String inside the call frame and never escapes, so only `Ok` is checked.
fn output_borrows_lifetime(loaded: &LoadedCrate, ty: &Value) -> bool {
    if let Some(rp) = ty.get("resolved_path") {
        let (_, path, short) = resolve_path_info(loaded, rp);
        let is_std_result = short == "Result"
            && (path.first().map(String::as_str) == Some("core")
                || path.first().map(String::as_str) == Some("std")
                || path.len() == 1);
        if is_std_result {
            return rp
                .pointer("/args/angle_bracketed/args/0/type")
                .is_some_and(contains_borrowed_lifetime);
        }
        if let Some(id_val) = rp.get("id") {
            let id_str = json_id_to_string(id_val);
            if let Some(alias_ty) = loaded
                .raw
                .pointer(&format!("/index/{id_str}/inner/type_alias/type"))
            {
                if let Some(alias_rp) = alias_ty.get("resolved_path") {
                    let alias_path = alias_rp.get("path").and_then(Value::as_str).unwrap_or("");
                    if alias_path.rsplit("::").next() == Some("Result") {
                        return rp
                            .pointer("/args/angle_bracketed/args/0/type")
                            .is_some_and(contains_borrowed_lifetime);
                    }
                }
            }
        }
    }
    contains_borrowed_lifetime(ty)
}

fn contains_borrowed_lifetime(ty: &Value) -> bool {
    if let Some(br) = ty.get("borrowed_ref") {
        if br.get("lifetime").and_then(Value::as_str) != Some("'static") {
            return true;
        }
        return br
            .get("type")
            .map(contains_borrowed_lifetime)
            .unwrap_or(false);
    }
    if let Some(rp) = ty.get("resolved_path") {
        if let Some(args) = rp
            .pointer("/args/angle_bracketed/args")
            .and_then(Value::as_array)
        {
            for a in args {
                if let Some(lt) = a.get("lifetime").and_then(Value::as_str) {
                    if lt != "'static" {
                        return true;
                    }
                }
                if let Some(t) = a.get("type") {
                    if contains_borrowed_lifetime(t) {
                        return true;
                    }
                }
            }
        }
    }
    if let Some(tup) = ty.get("tuple").and_then(Value::as_array) {
        return tup.iter().any(contains_borrowed_lifetime);
    }
    if let Some(inner) = ty.get("slice") {
        return contains_borrowed_lifetime(inner);
    }
    false
}

fn contains_closure_or_fn_ptr(ty: &Value) -> bool {
    if ty.get("function_pointer").is_some() {
        return true;
    }
    if let Some(bounds) = ty.get("impl_trait").and_then(Value::as_array) {
        let mut names = Vec::new();
        push_trait_bound_names(bounds, &mut names);
        if names
            .iter()
            .any(|n| matches!(n.as_str(), "Fn" | "FnMut" | "FnOnce"))
        {
            return true;
        }
    }
    if let Some(inner) = ty.pointer("/borrowed_ref/type") {
        return contains_closure_or_fn_ptr(inner);
    }
    false
}

fn contains_raw_ptr(ty: &Value) -> bool {
    if ty.get("raw_pointer").is_some() {
        return true;
    }
    if let Some(inner) = ty.pointer("/borrowed_ref/type") {
        return contains_raw_ptr(inner);
    }
    false
}

fn has_doc_hidden_attr(item: &Value) -> bool {
    let Some(attrs) = item.get("attrs").and_then(Value::as_array) else {
        return false;
    };
    attrs.iter().any(|a| match a {
        Value::String(s) => s.contains("doc(hidden") || s.contains("hidden"),
        Value::Object(map) => map
            .get("other")
            .and_then(Value::as_str)
            .map(|s| s.contains("doc(") && s.contains("hidden"))
            .unwrap_or(false),
        _ => false,
    })
}

fn json_id_to_string(v: &Value) -> String {
    match v {
        Value::Number(n) => n.to_string(),
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }
}

fn record_span_file(item: &Value, root_src: &Path, visited: &mut BTreeSet<PathBuf>) {
    let Some(fname) = item.pointer("/span/filename").and_then(Value::as_str) else {
        return;
    };
    let p = PathBuf::from(fname);
    if p.is_absolute() && p.is_file() {
        visited.insert(p);
        return;
    }
    if let Some(parent) = root_src.parent() {
        // Walk up to crate root (parent of src/) to resolve relative span filenames like `src/lib.rs`
        for anc in parent.ancestors().take(3) {
            let cand = anc.join(&p);
            if cand.is_file() {
                visited.insert(cand);
                return;
            }
        }
    }
}

fn collect_source_hashes(
    root_src: &Path,
    visited: &BTreeSet<PathBuf>,
) -> Result<Map<String, Value>> {
    let mut map = Map::new();
    let root_name = root_src
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("lib.rs")
        .to_owned();
    map.insert(root_name, Value::String(sha256_file(root_src)?));

    let base_dir = root_src.parent().unwrap_or(Path::new("."));
    for path in visited {
        if path == root_src || !path.is_file() {
            continue;
        }
        let key = path
            .strip_prefix(base_dir)
            .unwrap_or(path)
            .to_string_lossy()
            .replace('\\', "/");
        map.insert(key, Value::String(sha256_file(path)?));
    }
    Ok(map)
}

fn sha256_file(path: &Path) -> Result<String> {
    let bytes = fs::read(path).with_context(|| format!("failed to read {}", path.display()))?;
    Ok(sha256_bytes(&bytes))
}

fn sha256_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    format!("{:x}", hasher.finalize())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_tmp(prefix: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("{prefix}-{}-{nanos}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn resolves_chained_aliases_macros_globs_hidden_and_cross_crate_reexports() {
        let root = unique_tmp("sb-rust-observer");
        let dep_dir = root.join("dep_crate");
        let app_dir = root.join("app_crate");
        fs::create_dir_all(dep_dir.join("src")).unwrap();
        fs::create_dir_all(app_dir.join("src")).unwrap();

        fs::write(
            dep_dir.join("Cargo.toml"),
            r#"[package]
name = "dep_crate"
version = "1.2.3"
edition = "2021"
"#,
        )
        .unwrap();
        fs::write(
            dep_dir.join("src/lib.rs"),
            r#"pub fn ext_helper(x: i64) -> i64 { x + 10 }
"#,
        )
        .unwrap();

        fs::write(
            app_dir.join("Cargo.toml"),
            r#"[package]
name = "app_crate"
version = "0.1.0"
edition = "2021"

[dependencies]
dep_alias = { package = "dep_crate", path = "../dep_crate" }
"#,
        )
        .unwrap();
        fs::write(
            app_dir.join("src/lib.rs"),
            r#"mod inner {
    pub fn compute(x: i64) -> i64 { x * 2 }
}
mod glob_mod {
    pub fn from_glob(x: bool) -> bool { !x }
    #[doc(hidden)]
    pub fn hidden_in_glob() -> i64 { 0 }
}
macro_rules! gen_fn {
    ($name:ident) => {
        pub fn $name(s: &str) -> String { s.to_owned() }
    };
}
pub use inner::compute as alias_a;
pub use inner::compute as alias_b;
pub use glob_mod::*;
pub use dep_alias::ext_helper as reexported_ext;
gen_fn!(macro_fn);
pub fn borrowed_ret<'a>(s: &'a str) -> &'a str { s }
pub fn static_label() -> &'static str { "ok" }
pub mod lookalike {
 pub trait Write {fn other(&self);}
 pub struct Fake;
 impl Write for Fake {fn other(&self){}}
 pub trait AsRef<T> {}
 pub trait Into<T> {}
}
pub use lookalike::Fake;
pub fn fake_ref<T: lookalike::AsRef<String>>(_: T) {}
pub fn fake_into<T: lookalike::Into<String>>(_: T) {}
pub fn take_as_ref_bytes<B: AsRef<[u8]>>(b: B) -> usize { b.as_ref().len() }
pub fn take_impl_str(s: impl AsRef<str>) -> String { s.as_ref().to_owned() }
pub fn take_into_string<S: Into<String>>(s: S) -> String { s.into() }
pub struct Sink(Vec<u8>);
impl Sink {
    pub fn new() -> Self { Self(Vec::new()) }
    pub fn finish(self) -> Vec<u8> { self.0 }
}
impl std::io::Write for Sink {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> { self.0.extend_from_slice(buf); Ok(buf.len()) }
    fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
}
"#,
        )
        .unwrap();

        // Generate Cargo.lock so --locked succeeds
        let status = Command::new("cargo")
            .args(["generate-lockfile", "--manifest-path"])
            .arg(app_dir.join("Cargo.toml"))
            .status()
            .unwrap();
        assert!(status.success());

        let out_str = inspect(&app_dir.join("Cargo.toml"), "app_crate", None).unwrap();
        let out: Value = serde_json::from_str(&out_str).unwrap();
        let items = out["items"].as_array().unwrap();

        let by_name = |name: &str| {
            items
                .iter()
                .find(|i| i["name"].as_str() == Some(name) && i["owner_name"].is_null())
        };

        // Relocation may change artifacts, never the defining package.
        let moved = root.join("elsewhere");
        for dir in [&app_dir, &dep_dir] {
            let dest = moved.join(dir.file_name().unwrap());
            fs::create_dir_all(dest.join("src")).unwrap();
            for file in ["Cargo.toml", "src/lib.rs", "Cargo.lock"] {
                if dir.join(file).exists() {
                    fs::copy(dir.join(file), dest.join(file)).unwrap();
                }
            }
        }
        let relocated: Value = serde_json::from_str(
            &inspect(&moved.join("app_crate/Cargo.toml"), "app_crate", None).unwrap(),
        )
        .unwrap();
        assert_eq!(
            out["resolution"]["package_id"],
            relocated["resolution"]["package_id"]
        );
        for original in items {
            let copy = relocated["items"]
                .as_array()
                .unwrap()
                .iter()
                .find(|i| {
                    i["name"] == original["name"] && i["owner_name"] == original["owner_name"]
                })
                .unwrap();
            let origin = &original["rust_identity"]["package_origin"];
            assert!(origin.is_object());
            assert_eq!(origin, &copy["rust_identity"]["package_origin"]);
        }

        // 1. Chained aliases resolve to the SAME defining canonical path
        let a = by_name("alias_a").expect("alias_a discovered");
        let b = by_name("alias_b").expect("alias_b discovered");
        assert_eq!(
            a["rust_identity"]["defining_item"]["canonical_path"],
            json!(["app_crate", "inner", "compute"])
        );
        assert_eq!(
            b["rust_identity"]["defining_item"]["canonical_path"],
            json!(["app_crate", "inner", "compute"])
        );

        // 2. Glob expands visible item and omits #[doc(hidden)]
        assert!(by_name("from_glob").is_some());
        assert!(by_name("hidden_in_glob").is_none());

        // 3. Macro-generated function discovered post-expansion
        let m = by_name("macro_fn").expect("macro_fn discovered");
        assert_eq!(m["args"], json!(["&str"]));
        assert_eq!(m["result"], json!("String"));
        assert_eq!(m["eligibility"], json!("direct"));

        // 4. Cross-crate renamed dependency re-export resolved via .rmeta bijection
        let ext = by_name("reexported_ext").expect("reexported_ext discovered");
        assert_eq!(ext["args"], json!(["i64"]));
        assert_eq!(ext["result"], json!("i64"));
        assert_eq!(
            ext["rust_identity"]["package_origin"]["name"],
            json!("dep_crate")
        );
        assert_eq!(
            ext["rust_identity"]["package_origin"]["version"],
            json!("1.2.3")
        );

        // 5. Borrowed return classified as unsupported with CaptureLossReason,
        //    while &'static str is direct (not borrowing an input lifetime)
        let br = by_name("borrowed_ret").expect("borrowed_ret discovered");
        assert_eq!(br["eligibility"], json!("unsupported"));
        assert!(br["loss_reasons"]
            .as_array()
            .unwrap()
            .iter()
            .any(|l| l["reason"] == "borrowed_return_lifetime"));
        let sl = by_name("static_label").expect("static_label discovered");
        assert_eq!(sl["eligibility"], json!("direct"));

        // 6. Crubit-style automatic bounded trait monomorphization
        let arb = by_name("take_as_ref_bytes").expect("take_as_ref_bytes");
        assert_eq!(arb["generic"], json!(false));
        assert_eq!(arb["args"], json!(["&[u8]"]));
        assert_eq!(arb["eligibility"], json!("direct"));
        let ais = by_name("take_impl_str").expect("take_impl_str");
        assert_eq!(ais["args"], json!(["&str"]));
        assert_eq!(ais["eligibility"], json!("direct"));
        let into_s = by_name("take_into_string").expect("take_into_string");
        assert_eq!(into_s["args"], json!(["String"]));
        assert_eq!(into_s["eligibility"], json!("direct"));

        assert!(!items
            .iter()
            .any(|i| i["owner_name"] == "Fake" && i["name"] == "write_all"));
        for name in ["fake_ref", "fake_into"] {
            assert_eq!(
                items.iter().find(|i| i["name"] == name).unwrap()["generic"],
                true
            );
        }
        // 7. Standard std::io::Write trait impl emits write_all alongside inherent methods
        let write_all = items
            .iter()
            .find(|i| i["owner_name"] == "Sink" && i["name"] == "write_all")
            .expect("Sink::write_all discovered via std::io::Write impl");
        assert_eq!(write_all["impl_trait"], json!("std::io::Write"));
        assert_eq!(write_all["receiver"]["kind"], json!("borrow_mut"));
        let finish = items
            .iter()
            .find(|i| i["owner_name"] == "Sink" && i["name"] == "finish")
            .expect("Sink::finish");
        assert_eq!(finish["receiver"]["kind"], json!("consume"));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn distinguishes_two_versions_of_same_crate_via_package_id_and_rmeta_bijection() {
        let root = unique_tmp("sb-rust-multiver");
        let v1_dir = root.join("dup_v1");
        let v2_dir = root.join("dup_v2");
        let app_dir = root.join("app");
        fs::create_dir_all(v1_dir.join("src")).unwrap();
        fs::create_dir_all(v2_dir.join("src")).unwrap();
        fs::create_dir_all(app_dir.join("src")).unwrap();

        for (dir, ver, ret) in [(&v1_dir, "1.0.0", "i64"), (&v2_dir, "2.0.0", "bool")] {
            fs::write(
                dir.join("Cargo.toml"),
                format!(
                    "[package]\nname = \"dup_local\"\nversion = \"{ver}\"\nedition = \"2021\"\n"
                ),
            )
            .unwrap();
            let body = if ret == "i64" { "1" } else { "true" };
            fs::write(
                dir.join("src/lib.rs"),
                format!("pub fn shared_fn() -> {ret} {{ {body} }}\n"),
            )
            .unwrap();
        }

        fs::write(
            app_dir.join("Cargo.toml"),
            r#"[package]
name = "multi_app"
version = "0.1.0"
edition = "2021"

[dependencies]
local_v1 = { package = "dup_local", version = "1.0.0", path = "../dup_v1" }
local_v2 = { package = "dup_local", version = "2.0.0", path = "../dup_v2" }
"#,
        )
        .unwrap();
        fs::write(
            app_dir.join("src/lib.rs"),
            r#"pub use local_v1::shared_fn as v1_fn;
pub use local_v2::shared_fn as v2_fn;
"#,
        )
        .unwrap();

        let status = Command::new("cargo")
            .args(["generate-lockfile", "--manifest-path"])
            .arg(app_dir.join("Cargo.toml"))
            .status()
            .unwrap();
        assert!(status.success());

        let out_str = inspect(&app_dir.join("Cargo.toml"), "multi_app", None).unwrap();
        let out: Value = serde_json::from_str(&out_str).unwrap();
        let items = out["items"].as_array().unwrap();

        let v1 = items.iter().find(|i| i["name"] == "v1_fn").expect("v1_fn");
        let v2 = items.iter().find(|i| i["name"] == "v2_fn").expect("v2_fn");
        assert_eq!(v1["result"], json!("i64"));
        assert_eq!(v2["result"], json!("bool"));
        assert_eq!(
            v1["rust_identity"]["package_origin"]["version"],
            json!("1.0.0")
        );
        assert_eq!(
            v2["rust_identity"]["package_origin"]["version"],
            json!("2.0.0")
        );
        assert_ne!(
            v1["rust_identity"]["package_origin"]["package_id"],
            v2["rust_identity"]["package_origin"]["package_id"]
        );
        assert_ne!(
            v1["rust_identity"]["rmeta_hash"],
            v2["rust_identity"]["rmeta_hash"]
        );

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn emits_canonical_type_asts_for_nested_and_disjoint_types() {
        let root = unique_tmp("sb-rust-type-ast");
        let app_dir = root.join("ast_demo");
        fs::create_dir_all(app_dir.join("src")).unwrap();
        fs::write(
            app_dir.join("Cargo.toml"),
            r#"[package]
name = "ast_demo"
version = "0.1.0"
edition = "2021"
"#,
        )
        .unwrap();
        fs::write(
            app_dir.join("src/lib.rs"),
            r#"pub mod alpha {
    pub struct Widget<T>(pub T);
    impl<T> Widget<T> {
        pub fn new(v: T) -> Self { Self(v) }
        pub fn items(&self) -> Option<Vec<i32>> { None }
    }
}
pub mod beta {
    pub struct Widget<T>(pub T);
}
pub use alpha::Widget;
pub struct Value(pub i32);
pub type AliasResult<T> = std::result::Result<T, std::io::Error>;

pub fn accept_beta(_w: &beta::Widget<u8>) -> i64 { 1 }
pub fn bare_value(_v: Value) -> i64 { 2 }
pub fn nested_ret(_xs: Vec<Option<i32>>) -> AliasResult<Option<Vec<bool>>> { Ok(None) }
"#,
        )
        .unwrap();

        let status = Command::new("cargo")
            .args(["generate-lockfile", "--manifest-path"])
            .arg(app_dir.join("Cargo.toml"))
            .status()
            .unwrap();
        assert!(status.success());

        let out_str = inspect(&app_dir.join("Cargo.toml"), "ast_demo", None).unwrap();
        let out: Value = serde_json::from_str(&out_str).unwrap();
        let items = out["items"].as_array().unwrap();

        let beta_fn = items.iter().find(|i| i["name"] == "accept_beta").expect("accept_beta");
        let beta_arg = &beta_fn["arg_types_ast"][0];
        assert_eq!(beta_arg["kind"], json!("borrowed_ref"));
        assert_eq!(beta_arg["inner"]["kind"], json!("resolved_path"));
        assert_eq!(beta_arg["inner"]["crate"], json!("ast_demo"));
        assert_eq!(beta_arg["inner"]["path"], json!(["ast_demo", "beta", "Widget"]));
        assert_eq!(beta_arg["inner"]["args"][0], json!({"kind": "primitive", "name": "u8"}));

        let val_fn = items.iter().find(|i| i["name"] == "bare_value").expect("bare_value");
        let val_arg = &val_fn["arg_types_ast"][0];
        assert_eq!(val_arg["crate"], json!("ast_demo"));
        assert_eq!(val_arg["path"], json!(["ast_demo", "Value"]));

        let nested = items.iter().find(|i| i["name"] == "nested_ret").expect("nested_ret");
        assert_eq!(nested["arg_types_ast"][0]["short"], json!("Vec"));
        assert_eq!(nested["arg_types_ast"][0]["args"][0]["short"], json!("Option"));
        assert_eq!(nested["result_ast"]["short"], json!("Result"));
        assert_eq!(nested["result_ast"]["args"][0]["short"], json!("Option"));
        assert_eq!(nested["result_ast"]["args"][0]["args"][0]["short"], json!("Vec"));

        let new_fn = items
            .iter()
            .find(|i| i["owner_name"] == "Widget" && i["name"] == "new")
            .expect("Widget::new");
        assert_eq!(new_fn["owner_canon"], json!(["ast_demo", "alpha", "Widget"]));
        assert_eq!(new_fn["result_ast"]["path"], json!(["ast_demo", "alpha", "Widget"]));
        assert_eq!(new_fn["result_ast"]["args"][0]["binder"], json!("owner"));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn handles_const_generics_deprecation_and_borrowed_err_semantics() {
        let root = unique_tmp("sb-rust-s41");
        let app_dir = root.join("s41_demo");
        fs::create_dir_all(app_dir.join("src")).unwrap();
        fs::write(
            app_dir.join("Cargo.toml"),
            r#"[package]
name = "s41_demo"
version = "0.1.0"
edition = "2021"
"#,
        )
        .unwrap();
        fs::write(
            app_dir.join("src/lib.rs"),
            r#"pub struct CapErr<'a>(pub &'a str);
pub struct Fixed<const CAP: usize>([u8; CAP]);
impl<const CAP: usize> Fixed<CAP> {
    pub fn from_text(s: &str) -> Result<Self, CapErr<'_>> {
        let _ = s;
        Ok(Self([0u8; CAP]))
    }
    pub fn size(&self) -> usize { CAP }
}

pub fn borrowed_ok(s: &str) -> Result<&str, ()> { Ok(s) }

#[deprecated(note = "use modern")]
pub fn legacy_add(a: i64, b: i64) -> i64 { a + b }
"#,
        )
        .unwrap();

        let status = Command::new("cargo")
            .args(["generate-lockfile", "--manifest-path"])
            .arg(app_dir.join("Cargo.toml"))
            .status()
            .unwrap();
        assert!(status.success());

        let out_str = inspect(&app_dir.join("Cargo.toml"), "s41_demo", None).unwrap();
        let out: Value = serde_json::from_str(&out_str).unwrap();
        let items = out["items"].as_array().unwrap();

        // Const-generic owner + Result<Self, CapErr<'_>> (Err borrows, Ok is owned!)
        let from_text = items
            .iter()
            .find(|i| i["owner_name"] == "Fixed" && i["name"] == "from_text")
            .expect("Fixed::from_text");
        assert_eq!(from_text["owner_generics"], json!(["CAP"]));
        assert_eq!(from_text["parameterized_owner"], json!(true));
        assert_eq!(from_text["eligibility"], json!("needs_handle"));
        assert_eq!(from_text["result_ast"]["args"][0]["args"][0]["name"], json!("CAP"));
        assert_eq!(from_text["result_ast"]["args"][0]["args"][0]["binder"], json!("owner"));

        // Result<&str, ()> still rejected as borrowed_return_lifetime
        let bad = items
            .iter()
            .find(|i| i["name"] == "borrowed_ok")
            .expect("borrowed_ok");
        assert_eq!(bad["eligibility"], json!("unsupported"));

        // #[deprecated] separated from restricted (explicit opt-in policy)
        let dep = items
            .iter()
            .find(|i| i["name"] == "legacy_add")
            .expect("legacy_add");
        assert_eq!(dep["deprecated"], json!(true));
        assert_eq!(dep["restricted"], json!(false));
        assert_eq!(dep["eligibility"], json!("needs_declaration"));

        let _ = fs::remove_dir_all(&root);
    }
}
