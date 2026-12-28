// Bounded syntax inventory for a trusted resolved source module. Never loads
// target code.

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

// Relate a borrowed input and Result payload to the same generic binder.
// The compiler still has to type-check the specialization in the actual guest.
fn generic_conversion(sig: &syn::Signature) -> Option<Value> {
    use syn::{GenericArgument, PathArguments, TypeParamBound, WherePredicate};
    let mut types = sig.generics.type_params();
    let param = types.next()?;
    if types.next().is_some()
        || sig.generics.const_params().next().is_some()
        || sig.inputs.len() != 1
    {
        return None;
    }
    let FnArg::Typed(arg) = sig.inputs.first()? else {
        return None;
    };
    let Type::Reference(input) = arg.ty.as_ref() else {
        return None;
    };
    if input.mutability.is_some() {
        return None;
    }
    let ReturnType::Type(_, output) = &sig.output else {
        return None;
    };
    let Type::Path(result) = output.as_ref() else {
        return None;
    };
    if result.qself.is_some() || result.path.segments.len() != 1 {
        return None;
    }
    let segment = result.path.segments.first()?;
    if segment.ident != "Result" {
        return None;
    }
    let PathArguments::AngleBracketed(args) = &segment.arguments else {
        return None;
    };
    if args.args.len() != 1 {
        return None;
    }
    let GenericArgument::Type(ok) = args.args.first()? else {
        return None;
    };
    let binder = param.ident.to_string();
    let predicates = sig
        .generics
        .where_clause
        .iter()
        .flat_map(|w| w.predicates.iter())
        .filter_map(|p| match p {
            WherePredicate::Type(t) if shape(&t.bounded_ty, 0).as_ref() == Some(&binder) => {
                Some(&t.bounds)
            }
            _ => None,
        })
        .flatten();
    for bound in param.bounds.iter().chain(predicates) {
        let TypeParamBound::Trait(t) = bound else {
            continue;
        };
        let name = &t.path.segments.last()?.ident;
        if name == "Serialize" && shape(&input.elem, 0).as_ref() == Some(&binder) {
            return Some(json!({"bound":"Serialize","borrow":"parameter","result":shape(ok,1)?}));
        }
        if name == "Deserialize" && shape(ok, 0).as_ref() == Some(&binder) {
            let borrow = match input.elem.as_ref() {
                Type::Slice(slice) if shape(&slice.elem, 0).as_deref() == Some("u8") => "bytes",
                ty if shape(ty, 0).as_deref() == Some("str") => "string",
                _ => return None,
            };
            return Some(json!({"bound":"Deserialize","borrow":borrow,"result":"parameter"}));
        }
    }
    None
}

/// Record public declarations before applying any transport type restrictions.
pub fn declarations(items: &[Item]) -> Result<Vec<Value>, String> {
    use quote::ToTokens;
    let mut rows = Vec::new();
    let mut record = |implementation: Option<&syn::ItemImpl>,
                      sig: &syn::Signature,
                      attrs: &[syn::Attribute]| {
        let owner = implementation.map(|i| i.self_ty.as_ref());
        let owner_attrs = implementation.map_or(&[][..], |i| i.attrs.as_slice());
        let owner_name = owner.and_then(|ty| match ty {
            Type::Path(p) if p.qself.is_none() && p.path.segments.len() == 1 => {
                Some(p.path.segments.first()?.ident.to_string())
            }
            _ => None,
        });
        let parameter = implementation.and_then(|i| {
            let ident = &i.generics.type_params().next()?.ident;
            let Type::Path(p) = i.self_ty.as_ref() else {
                return None;
            };
            let syn::PathArguments::AngleBracketed(a) = &p.path.segments.last()?.arguments else {
                return None;
            };
            match a.args.first()? {
                syn::GenericArgument::Type(Type::Path(t))
                    if a.args.len() == 1 && t.path.is_ident(ident) =>
                {
                    Some(ident)
                }
                _ => None,
            }
        });
        let tokens = |ty: &Type| ty.to_token_stream().to_string().replace(' ', "");
        let args: Vec<_> = sig
            .inputs
            .iter()
            .map(|arg| match arg {
                // A borrow lasts only for this call. Keep the exact lifetime in signature.
                FnArg::Typed(p) => match &*p.ty {
                    Type::Reference(r) if r.mutability.is_none() => {
                        json!(format!("&{}", tokens(&r.elem)))
                    }
                    Type::Path(t) => {
                        let position = |g: &syn::Generics| {
                            g.type_params()
                                .position(|param| t.path.is_ident(&param.ident))
                        };
                        if let Some(index) = position(&sig.generics) {
                            json!({"binder": "method", "index": index})
                        } else if let Some(index) =
                            implementation.and_then(|i| position(&i.generics))
                        {
                            json!({"binder":"owner", "index":index})
                        } else {
                            json!(tokens(&p.ty))
                        }
                    }
                    ty => json!(tokens(ty)),
                },
                FnArg::Receiver(_) => json!("self"),
            })
            .collect();
        let result = match &sig.output {
            ReturnType::Default => "()".into(),
            ReturnType::Type(_, ty) => tokens(ty),
        };
        let conditions: Vec<_> = owner_attrs
            .iter()
            .chain(attrs)
            .filter(|a| a.path().is_ident("cfg") || a.path().is_ident("cfg_attr"))
            .map(|a| a.meta.to_token_stream().to_string())
            .collect();
        let restricted = !conditions.is_empty()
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
            "owner_name":owner_name,
            "parameterized_owner":parameter.is_some(),
            "name": sig.ident.to_string(),
            "signature": sig.to_token_stream().to_string(),
            "args": args,
            "result": result,
            "conditions": conditions,
            "restricted": restricted,
            "generic_conversion":generic_conversion(sig),
            "generic": !sig.generics.params.is_empty()
        }));
    };
    for item in items {
        match item {
            Item::Fn(f) if matches!(f.vis, Visibility::Public(_)) => record(None, &f.sig, &f.attrs),
            Item::Impl(i) if i.trait_.is_none() => {
                for member in &i.items {
                    if let syn::ImplItem::Fn(f) = member {
                        if matches!(f.vis, Visibility::Public(_)) {
                            record(Some(i), &f.sig, &f.attrs);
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
    Ok(rows)
}

#[cfg(test)]
mod tests {
    use super::inventory;
    use serde_json::json;
    use std::collections::BTreeSet;

    #[test]
    fn reader_input_tracks_the_owner_binder_and_rejects_concrete_specializations() {
        let file = syn::parse_file(
            "impl<Source: Read> Reader<Source> {
          pub fn new(r:Source)->Self{todo!()}
        }
        impl Reader<R> {pub fn other(r:R)->Self{todo!()}}",
        )
        .unwrap();
        let rows = super::declarations(&file.items).unwrap();
        assert_eq!(rows[0]["args"][0], json!({"binder":"owner","index":0}));
        assert_eq!(rows[1]["args"][0], "R");
        assert_eq!(rows[1]["parameterized_owner"], false);
    }

    #[test]
    fn conversion_follows_the_bound_type_parameter() {
        let conversion = |source: &str| {
            super::generic_conversion(&syn::parse_str::<syn::ItemFn>(source).unwrap().sig)
        };
        let renamed =
            conversion("fn encode<Other: Serialize>(x:&Other)->Result<Vec<u8>> {todo!()}").unwrap();
        assert_eq!(renamed["result"], "Vec<u8>");
        assert!(
            conversion("fn encode<Other: Serialize>(x:&str)->Result<Vec<u8>> {todo!()}").is_none()
        );
        assert!(conversion("fn encode<Other>(x:&Other)->Result<Vec<u8>> {todo!()}").is_none());
    }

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
