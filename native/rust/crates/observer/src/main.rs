// Bounded syntax inventory for a trusted resolved source module. Never loads
// target code. Visibility across modules and re-exports needs a graph resolver.
use serde_json::{json, Map, Value};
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

fn describe(f: &syn::ItemFn) -> Result<Value, String> {
    let sig = &f.sig;
    if sig.asyncness.is_some() || sig.unsafety.is_some() || sig.abi.is_some()
        || sig.variadic.is_some() || !sig.generics.params.is_empty() || sig.inputs.len() > 16 {
        return Err("unsupported signature".into());
    }
    let mut inputs = Vec::new();
    for input in &sig.inputs {
        let FnArg::Typed(arg) = input else { return Err("receiver".into()); };
        inputs.push(scalar(&arg.ty)?);
    }
    let ReturnType::Type(_, out) = &sig.output else { return Err("missing result".into()); };
    let mut docs = Vec::new();
    let mut hidden = false;
    let mut deprecated = false;
    for attr in &f.attrs {
        if attr.path().is_ident("deprecated") { deprecated = true; }
        if attr.path().is_ident("doc") && attr.parse_args::<syn::Ident>().is_ok_and(|id| id == "hidden") {
            hidden = true;
        }
        if attr.path().is_ident("cfg") || attr.path().is_ident("cfg_attr") {
            return Err("requires resolved cfg".into());
        }
        if let syn::Meta::NameValue(pair) = &attr.meta {
            if pair.path.is_ident("doc") {
                if let syn::Expr::Lit(lit) = &pair.value {
                    if let syn::Lit::Str(text) = &lit.lit { docs.push(text.value()); }
                }
            }
        }
    }
    Ok(json!({"args": inputs, "result": scalar(out)?, "hidden": hidden, "deprecated": deprecated, "doc": docs.join("\n")}))
}

fn main() -> Result<(), String> {
    let mut args = env::args().skip(1).peekable();
    let input: Box<dyn Read> = if args.peek().map(String::as_str) == Some("--source") {
        args.next();
        let file = args.next().ok_or("missing source path")?;
        Box::new(std::fs::File::open(file).map_err(|e| e.to_string())?)
    } else { Box::new(io::stdin()) };
    let module = args.next().ok_or("expected dependency module")?;
    let mut selected: std::collections::BTreeSet<_> = args.collect();
    let automatic = selected.is_empty();
    let mut source = String::new();
    input.take(4_194_305).read_to_string(&mut source).map_err(|e| e.to_string())?;
    if source.len() > 4_194_304 || selected.len() > 1024 { return Err("input limit".into()); }
    let file = syn::parse_file(&source).map_err(|e| e.to_string())?;
    let mut functions = Map::new();
    let mut failures = Map::new();
    for item in file.items {
        let Item::Fn(f) = item else { continue };
        if !matches!(f.vis, Visibility::Public(_)) { continue; }
        let name = f.sig.ident.to_string();
        let path = format!("{module}::{name}");
        if functions.contains_key(&path) || failures.contains_key(&path) {
            return Err(format!("ambiguous export {path}"));
        }
        if !automatic && !selected.remove(&name) { continue; }
        if functions.len() + failures.len() >= 1024 { return Err("selection limit".into()); }
        match describe(&f) {
            Ok(value) => { functions.insert(path, value); }
            Err(reason) if automatic => { failures.insert(path, json!(reason)); }
            Err(reason) => return Err(format!("{path}: {reason}")),
        }
    }
    if !selected.is_empty() { return Err(format!("unresolved exports {selected:?}")); }
    println!("{}", json!({"schema": "snakebridge.rust.observation/1", "functions": functions,
                          "failures": failures, "coverage": "module_syntax"}));
    Ok(())
}
