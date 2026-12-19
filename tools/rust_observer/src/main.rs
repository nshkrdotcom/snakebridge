// Offline syntax observation for one trusted module. Never loads the target.
// Cargo resolution, feature selection and final type checking are build steps.
use serde_json::{json, Map};
use std::{env, io::{self, Read}};
use syn::{FnArg, Item, ReturnType, Type, Visibility};

fn scalar(ty: &Type) -> Result<String, String> {
    if let Type::Path(path) = ty {
        if path.qself.is_none() {
            for name in ["String", "bool", "i64"] {
                if path.path.is_ident(name) { return Ok(name.into()); }
            }
        }
    }
    Err("expected owned String, bool or i64".into())
}

fn main() -> Result<(), String> {
    let mut args = env::args().skip(1);
    let module = args.next().ok_or("expected dependency module and selected function names")?;
    let mut selected: std::collections::BTreeSet<_> = args.collect();
    if selected.is_empty() || selected.len() > 1024 { return Err("invalid selection".into()); }
    let mut source = String::new();
    io::stdin().take(4_194_305).read_to_string(&mut source).map_err(|e| e.to_string())?;
    if source.len() > 4_194_304 { return Err("module too large".into()); }
    let file = syn::parse_file(&source).map_err(|e| e.to_string())?;
    let mut functions = Map::new();
    for item in file.items {
        let Item::Fn(f) = item else { continue };
        let sig = f.sig;
        let name = sig.ident.to_string();
        let path = format!("{module}::{name}");
        if functions.contains_key(&path) { return Err(format!("ambiguous export {path}")); }
        if !selected.remove(&name) { continue; }
        if !matches!(f.vis, Visibility::Public(_)) || sig.asyncness.is_some()
            || sig.unsafety.is_some() || sig.abi.is_some() || sig.variadic.is_some()
            || !sig.generics.params.is_empty() || sig.inputs.len() > 16 {
            return Err(format!("unsupported signature {path}"));
        }
        let mut inputs = Vec::new();
        for input in sig.inputs {
            let FnArg::Typed(arg) = input else { return Err(format!("receiver in {path}")); };
            inputs.push(scalar(&arg.ty)?);
        }
        let ReturnType::Type(_, out) = sig.output else { return Err(format!("missing result {path}")); };
        functions.insert(path, json!({"args": inputs, "result": scalar(&out)?}));
    }
    if !selected.is_empty() { return Err(format!("unresolved exports {selected:?}")); }
    println!("{}", json!({"schema": "snakebridge.rust.observation/1", "functions": functions}));
    Ok(())
}
