//! Public declarations and named crate-local re-exports in one selected namespace.
//! Source observations never decide Cargo feature activation.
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
    conditions: BTreeMap<String, Vec<String>>,
}

fn conditional(attrs: &[syn::Attribute]) -> bool {
    attrs.iter().any(|a| {
        a.path().is_ident("cfg") || a.path().is_ident("cfg_attr") || a.path().is_ident("path")
    })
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
        Ok(syn::parse_file(&source).map_err(|e| e.to_string())?.items)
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
            // Re-exports may cross private modules whose visibility varies with cfg.
            // Only follow alternatives pointing to the same ordinary source file.
            let same_file = |item: &syn::ItemMod| {
                item.content.is_none() && item.attrs.iter().all(|a| {
                    !a.path().is_ident("path") && (!a.path().is_ident("cfg_attr")
                       || a.parse_args_with(syn::punctuated::Punctuated::<syn::Meta, syn::Token![,]>::parse_terminated)
                           .is_ok_and(|args| args.iter().skip(1).all(|x| x.path().is_ident("doc"))))
                })
            };
            if (conditional(&m.attrs) && (public || !same_file(m)))
                || matches.any(|alt| public || !same_file(m) || !same_file(alt))
                || (public && !matches!(m.vis, Visibility::Public(_)))
            {
                return Ok(None);
            }
            use quote::ToTokens;
            let conditions: Vec<_> = parent
                .iter()
                .filter_map(|item| match item {
                    Item::Mod(m) if m.ident == name => Some(m.attrs.iter()),
                    _ => None,
                })
                .flatten()
                .filter(|a| a.path().is_ident("cfg") || a.path().is_ident("cfg_attr"))
                .map(|a| a.meta.to_token_stream().to_string())
                .collect();
            if !conditions.is_empty() {
                self.conditions.insert(parts[..=i].join("::"), conditions);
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
    skipped: &mut Vec<Value>,
    restricted: bool,
) {
    use quote::ToTokens;
    match tree {
        UseTree::Group(g) => {
            for part in &g.items {
                imports(part, prefix, groups, skipped, restricted)
            }
        }
        UseTree::Path(p) if prefix.len() < 33 => {
            prefix.push(p.ident.to_string());
            imports(&p.tree, prefix, groups, skipped, restricted);
            prefix.pop();
        }
        UseTree::Name(n)
            if !restricted && prefix.first().is_some_and(|x| x == "crate") && prefix.len() > 1 =>
        {
            groups
                .entry(prefix[1..].to_vec())
                .or_default()
                .insert((n.ident.to_string(), n.ident.to_string()));
        }
        UseTree::Rename(n)
            if !restricted
                && prefix.first().is_some_and(|x| x == "crate")
                && prefix.len() > 1
                && n.rename != "_" =>
        {
            groups
                .entry(prefix[1..].to_vec())
                .or_default()
                .insert((n.ident.to_string(), n.rename.to_string()));
        }
        _ => {
            let name = match tree {
                UseTree::Name(n) if n.ident == "self" => prefix.last().cloned(),
                UseTree::Name(n) => Some(n.ident.to_string()),
                UseTree::Rename(n) if n.rename != "_" => Some(n.rename.to_string()),
                _ => None,
            };
            let mut path = prefix.clone();
            path.push(tree.to_token_stream().to_string());
            skipped.push(json!({"name":name,"source":path.join("::"),"reason":
                if restricted {"conditional_or_absolute_import"} else {"unsupported_import"}}));
        }
    }
}

pub fn discover(root: &Path, scope: &[String]) -> Result<Value, String> {
    let root = root.canonicalize().map_err(|e| e.to_string())?;
    let mut graph = Graph {
        base: root.parent().ok_or("invalid root")?.into(),
        hashes: BTreeMap::new(),
        sources: BTreeMap::new(),
        bytes: 0,
        conditions: BTreeMap::new(),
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
            imports(
                &u.tree,
                &mut vec![],
                &mut groups,
                &mut skipped,
                conditional(&u.attrs) || u.leading_colon.is_some(),
            );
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
            json!({"name":alias,"source":format!("crate::{}::{n}", path.join("::")),
                   "reason":"unresolved_public_import"})
        }));
        if rows.len() > 4096 {
            return Err("inventory limit".into());
        }
    }
    Ok(
        json!({"sources":graph.hashes,"module_conditions":graph.conditions,"items":rows,"unprojected_imports":skipped}),
    )
}
