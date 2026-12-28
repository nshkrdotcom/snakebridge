use std::{env, path::PathBuf};

fn main() -> Result<(), String> {
    let mut args = env::args().skip(1).peekable();
    match args.next().as_deref() {
        Some("--inspect") => {
            let mut manifest: Option<PathBuf> = None;
            let mut namespace: Option<String> = None;
            let mut toolchain: Option<String> = None;
            while let Some(flag) = args.next() {
                match flag.as_str() {
                    "--manifest" => {
                        manifest = Some(PathBuf::from(args.next().ok_or("missing --manifest path")?));
                    }
                    "--namespace" => {
                        namespace = Some(args.next().ok_or("missing --namespace value")?);
                    }
                    "--toolchain" => {
                        toolchain = Some(args.next().ok_or("missing --toolchain value")?);
                    }
                    other => return Err(format!("unknown flag {other}")),
                }
            }
            let manifest = manifest.ok_or("missing --manifest")?;
            let namespace = namespace.ok_or("missing --namespace")?;
            let out = snakebridge_rust_observer::inspect(
                &manifest,
                &namespace,
                toolchain.as_deref(),
            )
            .map_err(|e| format!("{e:#}"))?;
            println!("{out}");
            Ok(())
        }
        Some("--json") => {
            let json_path = PathBuf::from(args.next().ok_or("missing rustdoc JSON path")?);
            let namespace = args.next().ok_or("missing namespace")?;
            let out = snakebridge_rust_observer::inspect_rustdoc_json(&json_path, &namespace)
                .map_err(|e| format!("{e:#}"))?;
            println!("{out}");
            Ok(())
        }
        other => Err(format!(
            "usage: snakebridge-rust-observer --inspect --manifest <Cargo.toml> --namespace <crate[::mod...]> [--toolchain <spec>] (got {:?})",
            other
        )),
    }
}
