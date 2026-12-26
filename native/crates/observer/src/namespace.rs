//! Public declarations and named crate-local re-exports in one selected namespace.
//! No macro expansion, build scripts or interpretation of conditional visibility.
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
                Item::Mod(m)
                    if m.ident == name
                        && !conditional(&m.attrs)
                        && (!public || matches!(m.vis, Visibility::Public(_))) =>
                {
                    Some(m)
                }
                _ => None,
            });
            let Some(m) = matches.next() else {
                return Ok(None);
            };
            if matches.next().is_some() {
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

type Imports = BTreeMap<Vec<String>, BTreeSet<String>>;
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
                .insert(n.ident.to_string());
        }
        _ => skipped.push(format!("{}::{}", prefix.join("::"), tree.to_token_stream())),
    }
}

pub fn discover(root: &Path, scope: &[String]) -> Result<Value, String> {
    use quote::ToTokens;
    let root = root.canonicalize().map_err(|e| e.to_string())?;
    let mut graph = Graph {
        base: root.parent().ok_or("invalid root")?.into(),
        hashes: BTreeMap::new(),
        sources: BTreeMap::new(),
        bytes: 0,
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
        row["owner"]
            .as_str()
            .is_none_or(|s| types.contains(s.split('<').next().unwrap()))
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
            for mut row in snakebridge_rust_observer::declarations(items)? {
                let name = row["owner"]
                    .as_str()
                    .unwrap_or_else(|| row["name"].as_str().unwrap())
                    .split('<')
                    .next()
                    .unwrap();
                if names.contains(name) {
                    found.insert(name.to_owned());
                    row["declared_in"] = json!(path);
                    rows.push(row);
                }
            }
        }
        names.retain(|n| !found.contains(n));
        skipped.extend(
            names
                .into_iter()
                .map(|n| format!("crate::{}::{n}", path.join("::"))),
        );
        if rows.len() > 4096 {
            return Err("inventory limit".into());
        }
    }
    Ok(json!({"sources":graph.hashes,"items":rows,"unprojected_imports":skipped}))
}
