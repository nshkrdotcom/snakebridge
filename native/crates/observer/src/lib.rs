// Bounded syntax inventory for a trusted resolved source module. Never loads
// target code. Visibility across modules and re-exports needs a graph resolver.
use serde_json::{json, Map, Value};

use syn::{FnArg, Item, ReturnType, Type, Visibility};

// Only walk the two supported container levels (Result around Vec).
fn shape(ty: &Type, depth: usize) -> Option<String> {
    let Type::Path(path) = ty else { return None };
    if path.qself.is_some() || path.path.leading_colon.is_some() || path.path.segments.len() != 1 {
        return None;
    }
    let segment = path.path.segments.first()?;
    match &segment.arguments {
        syn::PathArguments::None => Some(segment.ident.to_string()),
        syn::PathArguments::AngleBracketed(args) if depth > 0 && args.args.len() <= 2 => {
            let items = args
                .args
                .iter()
                .map(|item| match item {
                    syn::GenericArgument::Type(t) => shape(t, depth - 1),
                    _ => None,
                })
                .collect::<Option<Vec<_>>>()?;
            Some(format!("{}<{}>", segment.ident, items.join(",")))
        }
        _ => None,
    }
}

fn owned(ty: &Type, output: bool) -> Result<String, String> {
    let signature = shape(ty, 2).ok_or("unsupported type")?;
    match signature.as_str() {
        "String" | "bool" | "i64" | "f64" | "Vec<u8>" | "Vec<i64>" => Ok(signature),
        "Result<i64,String>" | "Result<Vec<u8>,String>" if output => Ok(signature),
        _ => Err("unsupported owned Rust type".into()),
    }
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
        inputs.push(owned(&arg.ty, false)?);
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
        json!({"args": inputs, "result": owned(out, true)?, "hidden": hidden, "deprecated": deprecated, "doc": docs.join("\n")}),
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

/// Record public declarations before applying any transport type restrictions.
pub fn api(source: &str) -> Result<Value, String> {
    use quote::ToTokens;
    if source.len() > 4_194_304 {
        return Err("source limit".into());
    }
    let file = syn::parse_file(source).map_err(|e| e.to_string())?;
    let mut rows = Vec::new();
    let mut record = |owner: Option<&Type>,
                      sig: &syn::Signature,
                      attrs: &[syn::Attribute],
                      conditional: bool| {
        let tokens = |ty: &Type| ty.to_token_stream().to_string().replace(' ', "");
        let args: Vec<_> = sig
            .inputs
            .iter()
            .map(|arg| match arg {
                // A borrow lasts only for this call. Keep the exact lifetime in signature.
                FnArg::Typed(p) => match &*p.ty {
                    Type::Reference(r) if r.mutability.is_none() => format!("&{}", tokens(&r.elem)),
                    ty => tokens(ty),
                },
                FnArg::Receiver(_) => "self".into(),
            })
            .collect();
        let result = match &sig.output {
            ReturnType::Default => "()".into(),
            ReturnType::Type(_, ty) => tokens(ty),
        };
        let restricted = conditional
            || sig.unsafety.is_some()
            || sig.asyncness.is_some()
            || sig.abi.is_some()
            || sig.variadic.is_some()
            || attrs.iter().any(|a| {
                a.path().is_ident("deprecated")
                    || a.path().is_ident("cfg")
                    || a.path().is_ident("cfg_attr")
                    || (a.path().is_ident("doc")
                        && a.meta.to_token_stream().to_string().contains("(hidden)"))
            });
        rows.push(json!({
            "owner": owner.map(tokens),
            "name": sig.ident.to_string(),
            "signature": sig.to_token_stream().to_string(),
            "args": args,
            "result": result,
            "restricted": restricted,
            "generic": !sig.generics.params.is_empty()
        }));
    };
    for item in &file.items {
        match item {
            Item::Fn(f) if matches!(f.vis, Visibility::Public(_)) => {
                record(None, &f.sig, &f.attrs, false)
            }
            Item::Impl(i) if i.trait_.is_none() => {
                let conditional = i
                    .attrs
                    .iter()
                    .any(|a| a.path().is_ident("cfg") || a.path().is_ident("cfg_attr"));
                for member in &i.items {
                    if let syn::ImplItem::Fn(f) = member {
                        if matches!(f.vis, Visibility::Public(_)) {
                            record(Some(&i.self_ty), &f.sig, &f.attrs, conditional);
                        }
                    }
                }
            }
            _ => {}
        }
    }
    if rows.len() > 4096 {
        return Err("inventory limit".into());
    }
    Ok(Value::Array(rows))
}

#[cfg(test)]
mod tests {
    use super::inventory;
    use std::collections::BTreeSet;

    #[test]
    fn supported_fallible_result_remains_explicit() {
        for ty in ["i64", "Vec<u8>"] {
            let source = format!("pub fn check(v: {ty}) -> Result<{ty}, String> {{ Ok(v) }}");
            let recorded = inventory("fixture", &source, BTreeSet::from(["check".into()])).unwrap();
            let value: serde_json::Value = serde_json::from_str(&recorded).unwrap();
            assert_eq!(
                value["functions"]["fixture::check"]["result"],
                format!("Result<{ty},String>")
            );
        }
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
