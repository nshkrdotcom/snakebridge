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

type PathName = (Vec<String>, String);
type Imports = BTreeMap<String, Vec<PathName>>;

fn imports(items: &[Item], scope: &[String], skipped: &mut Vec<Value>) -> Imports {
    use quote::ToTokens;
    let mut links = Imports::new();
    for item in items {
        let Item::Use(u) = item else {
            if let Item::Macro(m) = item {
                if m.ident.is_none() {
                    skipped.push(json!({"name":null,"source":m.mac.path.to_token_stream().to_string(),"reason":"unexpanded_macro"}));
                }
            }
            continue;
        };
        if !matches!(u.vis, Visibility::Public(_)) {
            continue;
        }
        let restricted = conditional(&u.attrs) || u.leading_colon.is_some();
        let mut todo = vec![(vec![], &u.tree)];
        while let Some((mut prefix, tree)) = todo.pop() {
            let (name, alias) = match tree {
                UseTree::Group(g) => {
                    todo.extend(g.items.iter().rev().map(|t| (prefix.clone(), t)));
                    continue;
                }
                UseTree::Path(p) if prefix.len() < 33 => {
                    prefix.push(p.ident.to_string());
                    todo.push((prefix, &p.tree));
                    continue;
                }
                UseTree::Name(n) if n.ident == "self" => ("self".into(), prefix.last().cloned()),
                UseTree::Name(n) => (n.ident.to_string(), Some(n.ident.to_string())),
                UseTree::Rename(n) if n.rename != "_" => {
                    (n.ident.to_string(), Some(n.rename.to_string()))
                }
                _ => (String::new(), None),
            };
            if !restricted && name != "self" {
                if let (Some(alias), Some(path)) = (&alias, local_path(scope, &prefix)) {
                    links.entry(alias.clone()).or_default().push((path, name));
                    continue;
                }
            }
            prefix.push(tree.to_token_stream().to_string());
            skipped.push(json!({"name":alias,"source":prefix.join("::"),"reason":
                if restricted {"conditional_or_absolute_import"} else {"unsupported_import"}}));
        }
    }
    links
}

// Bare paths can refer to external crates. Follow only unambiguous local roots.
fn local_path(scope: &[String], prefix: &[String]) -> Option<Vec<String>> {
    let (mut path, rest) = match prefix.first()?.as_str() {
        "crate" => (vec![], &prefix[1..]),
        "self" => (scope.to_vec(), &prefix[1..]),
        "super" => {
            let n = prefix.iter().take_while(|x| x.as_str() == "super").count();
            (scope[..scope.len().checked_sub(n)?].to_vec(), &prefix[n..])
        }
        _ => return None,
    };
    path.extend_from_slice(rest);
    Some(path)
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
    let mut skipped = vec![];
    let exports = imports(public, scope, &mut skipped);
    let mut cache = BTreeMap::new();
    let mut budget = 16384usize;
    for (alias, targets) in exports {
        for target in targets {
            let mut todo = vec![target.clone()];
            let mut visited = BTreeSet::new();
            let start = rows.len();
            while let Some((path, original)) = todo.pop() {
                budget = budget.checked_sub(1).ok_or("import traversal limit")?;
                if !visited.insert((path.clone(), original.clone())) {
                    continue;
                }
                if !cache.contains_key(&path) {
                    let Some(items) = graph.module(&path, false)? else {
                        continue;
                    };
                    let mut defs = BTreeMap::<String, Vec<Value>>::new();
                    for row in snakebridge_rust_observer::declarations(items)? {
                        let key = if row["owner"].is_null() {
                            &row["name"]
                        } else {
                            &row["owner_name"]
                        };
                        if let Some(key) = key.as_str() {
                            defs.entry(key.to_owned()).or_default().push(row);
                        }
                    }
                    cache.insert(path.clone(), (defs, imports(items, &path, &mut vec![])));
                }
                let (defs, links) = &cache[&path];
                if let Some(next) = links.get(&original) {
                    if next.len() + todo.len() > budget {
                        return Err("import traversal limit".into());
                    }
                    todo.extend(next.iter().cloned());
                }
                for row in defs.get(&original).into_iter().flatten() {
                    if !row["owner"].is_null() && original != alias {
                        continue;
                    }
                    if rows.len() >= 4096 {
                        return Err("inventory limit".into());
                    }
                    let mut candidate = row.clone();
                    candidate["declared_in"] = json!(path);
                    if original != alias {
                        candidate["declared_name"] = json!(original);
                        candidate["name"] = json!(alias);
                    }
                    rows.push(candidate);
                }
            }
            if rows.len() == start {
                let (mut path, name) = target;
                path.push(name);
                skipped.push(json!({"name":alias,"source":format!("crate::{}",path.join("::")),"reason":"unresolved_public_import"}));
            }
        }
    }
    Ok(
        json!({"sources":graph.hashes,"module_conditions":graph.conditions,"items":rows,"unprojected_imports":skipped}),
    )
}
