//! Public declarations and named crate-local re-exports in one selected namespace.
//! Only selected Cargo features are known. Unresolved conditions stay restricted.
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::{BTreeMap, BTreeSet},
    io::Read,
    path::{Path, PathBuf},
};
use syn::{Item, UseTree, Visibility};

struct Graph {
    base: PathBuf,
    hashes: BTreeMap<String, String>,
    sources: BTreeMap<Vec<String>, Vec<Item>>,
    bytes: usize,
    features: BTreeSet<String>,
}

fn conditional(attrs: &[syn::Attribute]) -> bool {
    attrs.iter().any(|a| {
        a.path().is_ident("cfg") || a.path().is_ident("cfg_attr") || a.path().is_ident("path")
    })
}

// Unknown predicates never establish visibility. Documentation-only cfg_attr
// is inert for execution. Keep path, derive and other conditional attributes.
fn feature(meta: &syn::Meta, enabled: &BTreeSet<String>, depth: u8) -> Option<bool> {
    use syn::{punctuated::Punctuated, Meta, Token};
    if depth == 0 {
        return None;
    }
    match meta {
        Meta::NameValue(kv) if kv.path.is_ident("feature") => {
            let syn::Expr::Lit(lit) = &kv.value else {
                return None;
            };
            let syn::Lit::Str(name) = &lit.lit else {
                return None;
            };
            Some(enabled.contains(&name.value()))
        }
        Meta::List(list) => {
            let items = list
                .parse_args_with(Punctuated::<Meta, Token![,]>::parse_terminated)
                .ok()?;
            let values = items
                .iter()
                .map(|m| feature(m, enabled, depth - 1))
                .collect::<Option<Vec<_>>>()?;
            if list.path.is_ident("not") && values.len() == 1 {
                Some(!values[0])
            } else if list.path.is_ident("all") {
                Some(values.iter().all(|v| *v))
            } else if list.path.is_ident("any") {
                Some(values.iter().any(|v| *v))
            } else {
                None
            }
        }
        _ => None,
    }
}

fn enabled(attrs: &mut Vec<syn::Attribute>, features: &BTreeSet<String>) -> bool {
    use syn::{punctuated::Punctuated, Meta, Token};
    let mut keep = true;
    attrs.retain(|a| {
        if a.path().is_ident("cfg_attr") {
            if let Ok(args) = a.parse_args_with(Punctuated::<Meta, Token![,]>::parse_terminated) {
                if args.len() > 1
                    && args.iter().skip(1).all(|x| {
                        x.path().is_ident("doc")
                            && x.require_list().is_ok_and(|l| {
                                l.parse_args::<Meta>()
                                    .is_ok_and(|m| m.path().is_ident("cfg"))
                            })
                    })
                {
                    return false;
                }
            }
        }
        if a.path().is_ident("cfg") {
            if let Some(active) = a
                .parse_args::<Meta>()
                .ok()
                .and_then(|m| feature(&m, features, 12))
            {
                keep &= active;
                return false;
            }
        }
        true
    });
    keep
}

fn select(items: &mut Vec<Item>, features: &BTreeSet<String>) {
    items.retain_mut(|item| match item {
        Item::Fn(f) => enabled(&mut f.attrs, features),
        Item::Struct(s) => enabled(&mut s.attrs, features),
        Item::Enum(e) => enabled(&mut e.attrs, features),
        Item::Use(u) => enabled(&mut u.attrs, features),
        Item::Mod(m) => {
            if let Some((_, ref mut body)) = m.content {
                select(body, features);
            }
            enabled(&mut m.attrs, features)
        }
        Item::Impl(i) => {
            i.items.retain_mut(|member| match member {
                syn::ImplItem::Fn(f) => enabled(&mut f.attrs, features),
                _ => true,
            });
            enabled(&mut i.attrs, features)
        }
        _ => true,
    });
}

impl Graph {
    fn load(&mut self, path: &Path) -> Result<Vec<Item>, String> {
        let file = path.canonicalize().map_err(|e| e.to_string())?;
        let key = file
            .strip_prefix(&self.base)
            .map_err(|_| "source outside crate root")?
            .to_string_lossy()
            .replace('\\', "/");
        if self.hashes.len() >= 128 || !file.is_file() {
            return Err("source file limit or invalid file".into());
        }
        let mut source = String::new();
        std::fs::File::open(file)
            .and_then(|f| f.take(4_194_305).read_to_string(&mut source))
            .map_err(|e| e.to_string())?;
        self.bytes += source.len();
        if source.len() > 4_194_304 || self.bytes > 16_777_216 {
            return Err("source byte limit".into());
        }
        self.hashes
            .insert(key, format!("{:x}", Sha256::digest(source.as_bytes())));
        let mut items = syn::parse_file(&source).map_err(|e| e.to_string())?.items;
        select(&mut items, &self.features);
        Ok(items)
    }

    fn module(&mut self, parts: &[String], public: bool) -> Result<Option<&[Item]>, String> {
        if parts.len() > 32 {
            return Err("module depth".into());
        }
        let mut dir = self.base.clone();
        for (i, name) in parts.iter().enumerate() {
            if !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') || name.is_empty() {
                return Ok(None);
            }
            let parent = &self.sources[&parts[..i]];
            let mut matches = parent.iter().filter_map(|item| match item {
                Item::Mod(m) if m.ident == name => Some(m),
                _ => None,
            });
            let Some(m) = matches.next() else {
                return Ok(None);
            };
            if matches.next().is_some()
                || conditional(&m.attrs)
                || (public && !matches!(m.vis, Visibility::Public(_)))
            {
                return Ok(None);
            }
            dir.push(name);
            let key = &parts[..=i];
            if !self.sources.contains_key(key) {
                let items = if let Some((_, items)) = &m.content {
                    items.clone()
                } else {
                    let flat = dir.with_extension("rs");
                    let nested = dir.join("mod.rs");
                    match (flat.is_file(), nested.is_file()) {
                        (true, false) => self.load(&flat)?,
                        (false, true) => self.load(&nested)?,
                        _ => return Ok(None),
                    }
                };
                self.sources.insert(key.to_vec(), items);
            }
        }
        Ok(Some(&self.sources[parts]))
    }
}

type Imports = BTreeMap<Vec<String>, BTreeSet<(String, String)>>;
fn imports(
    tree: &UseTree,
    prefix: &mut Vec<String>,
    groups: &mut Imports,
    skipped: &mut Vec<String>,
) {
    use quote::ToTokens;
    match tree {
        UseTree::Group(g) => {
            for part in &g.items {
                imports(part, prefix, groups, skipped)
            }
        }
        UseTree::Path(p) if prefix.len() < 33 => {
            prefix.push(p.ident.to_string());
            imports(&p.tree, prefix, groups, skipped);
            prefix.pop();
        }
        UseTree::Name(n) if prefix.first().is_some_and(|x| x == "crate") && prefix.len() > 1 => {
            groups
                .entry(prefix[1..].to_vec())
                .or_default()
                .insert((n.ident.to_string(), n.ident.to_string()));
        }
        UseTree::Rename(n)
            if prefix.first().is_some_and(|x| x == "crate")
                && prefix.len() > 1
                && n.rename != "_" =>
        {
            groups
                .entry(prefix[1..].to_vec())
                .or_default()
                .insert((n.ident.to_string(), n.rename.to_string()));
        }
        _ => skipped.push(format!("{}::{}", prefix.join("::"), tree.to_token_stream())),
    }
}

pub fn discover(
    root: &Path,
    scope: &[String],
    features: BTreeSet<String>,
) -> Result<Value, String> {
    use quote::ToTokens;
    let root = root.canonicalize().map_err(|e| e.to_string())?;
    let mut graph = Graph {
        base: root.parent().ok_or("invalid root")?.into(),
        hashes: BTreeMap::new(),
        sources: BTreeMap::new(),
        bytes: 0,
        features,
    };
    let items = graph.load(&root)?;
    graph.sources.insert(vec![], items);
    let public = graph
        .module(scope, true)?
        .ok_or("unresolved public module")?;
    let mut rows = snakebridge_rust_observer::declarations(public)?;
    // A public method alone does not export its receiver type.
    let types: BTreeSet<_> = public
        .iter()
        .filter_map(|item| {
            let (attrs, vis, name) = match item {
                Item::Struct(t) => (&t.attrs, &t.vis, &t.ident),
                Item::Enum(t) => (&t.attrs, &t.vis, &t.ident),
                Item::Union(t) => (&t.attrs, &t.vis, &t.ident),
                _ => return None,
            };
            (matches!(vis, Visibility::Public(_)) && !conditional(attrs)).then(|| name.to_string())
        })
        .collect();
    rows.retain(|row| {
        row["owner"].is_null()
            || row["owner_name"]
                .as_str()
                .is_some_and(|s| types.contains(s))
    });
    let mut groups = Imports::new();
    let mut skipped = vec![];
    for item in public {
        if let Item::Use(u) = item {
            if !matches!(u.vis, Visibility::Public(_)) {
                continue;
            }
            if conditional(&u.attrs) || u.leading_colon.is_some() {
                skipped.push(u.tree.to_token_stream().to_string());
            } else {
                imports(&u.tree, &mut vec![], &mut groups, &mut skipped);
            }
        }
    }
    for (path, mut names) in groups {
        let mut found = BTreeSet::new();
        if let Some(items) = graph.module(&path, false)? {
            for row in snakebridge_rust_observer::declarations(items)? {
                let owner = row["owner_name"].as_str();
                if owner.is_none() && !row["owner"].is_null() {
                    continue;
                }
                let name = owner.unwrap_or_else(|| row["name"].as_str().unwrap());
                for (original, alias) in &names {
                    if original != name || (owner.is_some() && original != alias) {
                        continue;
                    }
                    if rows.len() >= 4096 {
                        return Err("inventory limit".into());
                    }
                    let mut candidate = row.clone();
                    found.insert((original.clone(), alias.clone()));
                    candidate["declared_in"] = json!(path);
                    if original != alias {
                        candidate["declared_name"] = json!(original);
                        candidate["name"] = json!(alias);
                    }
                    rows.push(candidate);
                }
            }
        }
        names.retain(|n| !found.contains(n));
        skipped.extend(names.into_iter().map(|(n, alias)| {
            if n == alias {
                format!("crate::{}::{n}", path.join("::"))
            } else {
                format!("crate::{}::{n} as {alias}", path.join("::"))
            }
        }));
        if rows.len() > 4096 {
            return Err("inventory limit".into());
        }
    }
    Ok(json!({"sources":graph.hashes,"items":rows,"unprojected_imports":skipped}))
}
