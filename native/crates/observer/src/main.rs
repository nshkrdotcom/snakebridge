use snakebridge_rust_observer::command_owner::{Owner, Tool, Tools};
use std::{cell::RefCell, collections::BTreeMap, env, path::PathBuf};

fn main() -> Result<(), String> {
    let mut args = env::args().skip(1);
    match args.next().as_deref() {
        Some("--inspect") => {
            let mut options = BTreeMap::new();
            while let Some(flag) = args.next() {
                if !matches!(flag.as_str(), "--manifest" | "--namespace" | "--cargo"
                    | "--cargo-sha256" | "--rustc" | "--rustc-sha256" | "--rustdoc"
                    | "--rustdoc-sha256" | "--python" | "--python-sha256" | "--native-owner"
                    | "--native-owner-sha256" | "--timeout-ms" | "--owner-receipt") {
                    return Err(format!("unknown native observer flag {flag}"));
                }
                let value = args.next().ok_or_else(|| format!("missing {flag} value"))?;
                if value.is_empty() || value.len() > 4096 || options.insert(flag, value).is_some() {
                    return Err("duplicate or oversized native observer option".into());
                }
            }
            let get = |key: &str| options.get(key).ok_or_else(|| format!("missing {key}"));
            let tool = |name: &str| -> Result<Tool, String> {
                Tool::checked(PathBuf::from(get(&format!("--{name}"))?),
                    get(&format!("--{name}-sha256"))?.clone()).map_err(|error| format!("{error:#}"))
            };
            let tools = Tools { cargo:tool("cargo")?,rustc:tool("rustc")?,rustdoc:tool("rustdoc")?,
                python:tool("python")?,native_owner:tool("native-owner")? };
            let timeout_ms = get("--timeout-ms")?.parse::<u64>().map_err(|_| "invalid timeout")?;
            let owner = RefCell::new(Owner::new(tools, timeout_ms, PathBuf::from(get("--owner-receipt")?))
                .map_err(|error| format!("{error:#}"))?);
            let result = snakebridge_rust_observer::inspect_owned(
                &PathBuf::from(get("--manifest")?), get("--namespace")?, &owner);
            // Even a failed inspection joins its original spawn/wait/readers.
            // The caller independently verifies this receipt inside its charged
            // worker before treating this observer process as retired.
            owner.borrow_mut().finish().map_err(|error| format!("{error:#}"))?;
            println!("{}", result.map_err(|error| format!("{error:#}"))?);
            Ok(())
        }
        Some("--json") => {
            let json_path = PathBuf::from(args.next().ok_or("missing rustdoc JSON path")?);
            let namespace = args.next().ok_or("missing namespace")?;
            if args.next().is_some() { return Err("unexpected JSON inspection arguments".into()); }
            let out = snakebridge_rust_observer::inspect_rustdoc_json(&json_path, &namespace)
                .map_err(|error| format!("{error:#}"))?;
            println!("{out}");
            Ok(())
        }
        _ => Err("use --inspect with explicit pinned cargo/rustc/rustdoc/native Python/scope-source routes, original timeout and owner receipt; or --json PATH NAMESPACE".into()),
    }
}
