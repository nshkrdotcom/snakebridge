// Bounded syntax inventory for a trusted resolved source module. Never loads
// target code. Visibility across modules and re-exports needs a graph resolver.
use serde_json::{json, Map, Value};

use syn::{FnArg, Item, ReturnType, Type, Visibility};

fn scalar(ty: &Type) -> Result<String, String> {
    if let Type::Path(path) = ty {
        if path.qself.is_none() {
            if path.path.segments.len() == 1 && path.path.leading_colon.is_none() {
                let segment = &path.path.segments[0];
                if let syn::PathArguments::AngleBracketed(args) = &segment.arguments {
                    let types = args
                        .args
                        .iter()
                        .map(|arg| match arg {
                            syn::GenericArgument::Type(Type::Path(p)) if p.qself.is_none() => {
                                p.path.get_ident().map(|i| i.to_string()).or_else(|| {
                                    if segment.ident == "Result"
                                        && p.path.segments.len() == 1
                                        && p.path.segments[0].ident == "Vec"
                                    {
                                        scalar(&Type::Path(p.clone())).ok()
                                    } else {
                                        None
                                    }
                                })
                            }
                            _ => None,
                        })
                        .collect::<Option<Vec<_>>>()
                        .ok_or("unsupported type")?;
                    let signature = format!("{}<{}>", segment.ident, types.join(","));
                    if matches!(
                        signature.as_str(),
                        "Vec<u8>" | "Vec<i64>" | "Result<i64,String>" | "Result<Vec<u8>,String>"
                    ) {
                        return Ok(signature);
                    }
                }
            }
            for name in ["String", "bool", "i64", "f64"] {
                if path.path.is_ident(name) {
                    return Ok(name.into());
                }
            }
        }
    }
    Err("unsupported owned Rust type".into())
}

fn describe(f: &syn::ItemFn) -> Result<Value, String> {
    let sig = &f.sig;
    if sig.asyncness.is_some()
        || sig.unsafety.is_some()
        || sig.abi.is_some()
        || sig.variadic.is_some()
        || !sig.generics.params.is_empty()
        || sig.inputs.len() > 16
    {
        return Err("unsupported signature".into());
    }
    let mut inputs = Vec::new();
    for input in &sig.inputs {
        let FnArg::Typed(arg) = input else {
            return Err("receiver".into());
        };
        inputs.push(scalar(&arg.ty)?);
    }
    let ReturnType::Type(_, out) = &sig.output else {
        return Err("missing result".into());
    };
    let mut docs = Vec::new();
    let mut hidden = false;
    let mut deprecated = false;
    for attr in &f.attrs {
        if attr.path().is_ident("deprecated") {
            deprecated = true;
        }
        if attr.path().is_ident("doc")
            && attr
                .parse_args::<syn::Ident>()
                .is_ok_and(|id| id == "hidden")
        {
            hidden = true;
        }
        if attr.path().is_ident("cfg") || attr.path().is_ident("cfg_attr") {
            return Err("requires resolved cfg".into());
        }
        if let syn::Meta::NameValue(pair) = &attr.meta {
            if pair.path.is_ident("doc") {
                if let syn::Expr::Lit(lit) = &pair.value {
                    if let syn::Lit::Str(text) = &lit.lit {
                        docs.push(text.value());
                    }
                }
            }
        }
    }
    Ok(
        json!({"args": inputs, "result": scalar(out)?, "hidden": hidden, "deprecated": deprecated, "doc": docs.join("\n")}),
    )
}

/// Internal build API. Syntax in, recorded inventory out. No source acquisition.
pub fn inventory(
    module: &str,
    source: &str,
    mut selected: std::collections::BTreeSet<String>,
) -> Result<String, String> {
    let automatic = selected.is_empty();
    if source.len() > 4_194_304 || selected.len() > 1024 {
        return Err("input limit".into());
    }
    let file = syn::parse_file(source).map_err(|e| e.to_string())?;
    let mut functions = Map::new();
    let mut failures = Map::new();
    for item in file.items {
        let Item::Fn(f) = item else { continue };
        if !matches!(f.vis, Visibility::Public(_)) {
            continue;
        }
        let name = f.sig.ident.to_string();
        let path = format!("{module}::{name}");
        if functions.contains_key(&path) || failures.contains_key(&path) {
            return Err(format!("ambiguous export {path}"));
        }
        if !automatic && !selected.remove(&name) {
            continue;
        }
        if functions.len() + failures.len() >= 1024 {
            return Err("selection limit".into());
        }
        match describe(&f) {
            Ok(value) => {
                functions.insert(path, value);
            }
            Err(reason) if automatic => {
                failures.insert(path, json!(reason));
            }
            Err(reason) => return Err(format!("{path}: {reason}")),
        }
    }
    if !selected.is_empty() {
        return Err(format!("unresolved exports {selected:?}"));
    }
    Ok(
        json!({"schema": "snakebridge.rust.observation/1", "functions": functions,
                          "failures": failures, "coverage": "module_syntax"})
        .to_string(),
    )
}

#[cfg(test)]
mod tests {
    use super::inventory;
    use std::collections::BTreeSet;

    #[test]
    fn supported_fallible_result_remains_explicit() {
        let source = "pub fn check(v: i64) -> Result<i64, String> { Ok(v) }";
        let recorded = inventory("fixture", source, BTreeSet::from(["check".into()])).unwrap();
        let value: serde_json::Value = serde_json::from_str(&recorded).unwrap();
        assert_eq!(
            value["functions"]["fixture::check"]["result"],
            "Result<i64,String>"
        );
    }

    #[test]
    fn unsupported_owned_or_borrowed_results_fail_selected_observation() {
        for result in [
            "Result<Vec<i64>, String>",
            "Result<String, String>",
            "&str",
            "Vec<Vec<u8>>",
        ] {
            let source = format!("pub fn check(v: i64) -> {result} {{ panic!() }}");
            assert!(inventory("fixture", &source, BTreeSet::from(["check".into()])).is_err());
            let recorded = inventory("fixture", &source, BTreeSet::new()).unwrap();
            let value: serde_json::Value = serde_json::from_str(&recorded).unwrap();
            assert!(value["functions"].as_object().unwrap().is_empty());
            assert!(value["failures"]["fixture::check"].is_string());
        }
    }
}
