use serde_json::{json, Value};
use snakepit_wire::{Handler, Result};
type Output = Result<(Value, Vec<u8>)>;
pub trait CopyValue: Sized {
    fn read(v: &Value, b: &[u8]) -> Result<Self>;
    fn write(self) -> Output;
}
impl CopyValue for bool {
    fn read(v: &Value, _: &[u8]) -> Result<Self> {
        if v["type"] != "boolean" {
            return Err("type");
        }
        v["value"].as_bool().ok_or("boolean")
    }
    fn write(self) -> Output {
        Ok((json!({"type":"boolean","value":self}), vec![]))
    }
}
impl CopyValue for f64 {
    fn read(v: &Value, _: &[u8]) -> Result<Self> {
        if v["type"] != "float" {
            return Err("type");
        }
        v["value"].as_f64().filter(|v| v.is_finite()).ok_or("float")
    }
    fn write(self) -> Output {
        if !self.is_finite() {
            return Err("foreign_error");
        }
        Ok((json!({"type":"float","value":self}), vec![]))
    }
}
impl CopyValue for i64 {
    fn read(v: &Value, _: &[u8]) -> Result<Self> {
        if v["type"] != "integer" {
            return Err("type");
        }
        let s = v["value"].as_str().ok_or("int")?;
        s.parse::<i64>()
            .ok()
            .filter(|i| i.to_string() == s)
            .ok_or("int")
    }
    fn write(self) -> Output {
        Ok((json!({"type":"integer","value":self.to_string()}), vec![]))
    }
}
impl CopyValue for String {
    fn read(v: &Value, _: &[u8]) -> Result<Self> {
        if v["type"] != "string" {
            return Err("type");
        }
        Ok(v["value"].as_str().ok_or("text")?.to_owned())
    }
    fn write(self) -> Output {
        Ok((json!({"type":"string","value":self}), vec![]))
    }
}
impl CopyValue for Vec<u8> {
    fn read(v: &Value, b: &[u8]) -> Result<Self> {
        Ok(snakepit_wire::unary_bytes(v, b)?.to_vec())
    }
    fn write(self) -> Output {
        Ok((
            json!({"type":"bytes","value":{"offset":0,"length":self.len()}}),
            self,
        ))
    }
}
impl CopyValue for Vec<i64> {
    fn read(v: &Value, b: &[u8]) -> Result<Self> {
        if v["type"] != "list" {
            return Err("list");
        }
        v["value"]
            .as_array()
            .ok_or("list")?
            .iter()
            .map(|x| i64::read(x, b))
            .collect()
    }
    fn write(self) -> Output {
        let items: Vec<_> = self
            .into_iter()
            .map(|x| json!({"type":"integer","value":x.to_string()}))
            .collect();
        Ok((json!({"type":"list","value":items}), vec![]))
    }
}
pub struct Export {
    pub retain: bool,
    pub borrow: bool,
    pub name: &'static str,
    pub operation: &'static str,
    pub interface: &'static str,
    pub call: fn(&Value, &[u8]) -> Output,
}
use std::collections::BTreeMap;
enum Pending {
    Open(Value),
    Put(String, Value, Vec<u8>),
    Remove(String),
    Close,
}
pub struct Table {
    exports: &'static [Export],
    scope: Option<Value>,
    objects: BTreeMap<String, (Value, Vec<u8>)>,
    staged: Option<Pending>,
}
impl Table {
    pub fn new(exports: &'static [Export]) -> Result<Self> {
        if exports.is_empty() || !exports.windows(2).all(|w| w[0].name < w[1].name) {
            return Err("exports must be strictly ordered");
        }
        Ok(Self {
            exports,
            scope: None,
            objects: BTreeMap::new(),
            staged: None,
        })
    }
    fn buffer(&self, handle: &Value) -> Result<(&str, &[u8])> {
        let id = handle["id"].as_str().ok_or("handle")?;
        let (key, (expected, bytes)) = self.objects.get_key_value(id).ok_or("stale")?;
        if expected != handle {
            return Err("fence");
        }
        Ok((key, bytes))
    }
    fn control(&mut self, op: &Value, scope: &Value) -> Output {
        let payload = &op["payload"];
        if op["name"] == "open_scope" && self.scope.is_none() {
            let pairs = payload["value"].as_array().ok_or("scope")?;
            if payload["type"] != "map"
                || payload.as_object().map(|m| m.len()) != Some(2)
                || pairs.len() != 8
            {
                return Err("scope");
            }
            let mut fields = json!({});
            for pair in pairs {
                let [name, value] = pair.as_array().ok_or("scope")?.as_slice() else {
                    return Err("scope");
                };
                let key = name.as_str().ok_or("key")?;
                if fields.get(key).is_some() {
                    return Err("duplicate scope field");
                }
                fields[key] = match key {
                    "pool" if *value == json!({"type":"null"}) => Value::Null,
                    "generation" if value.as_object().map(|m| m.len()) == Some(2) => {
                        json!(u32::try_from(i64::read(value, &[])?).map_err(|_| "generation")?)
                    }
                    "authority_id" | "authority_epoch" | "domain_id" | "domain_epoch"
                    | "owner_id" | "id"
                        if value.as_object().map(|m| m.len()) == Some(2) =>
                    {
                        let id = String::read(value, &[])?;
                        if !(1..=256).contains(&id.len()) {
                            return Err("scope id");
                        }
                        Value::String(id)
                    }
                    _ => return Err("scope field"),
                };
            }
            self.staged = Some(Pending::Open(fields));
            return Ok((payload.clone(), vec![]));
        }
        if self.scope.as_ref() != Some(scope) {
            return Err("scope");
        }
        self.staged = Some(match op["name"].as_str() {
            Some("release") => {
                let [item] = payload["value"].as_array().ok_or("release")?.as_slice() else {
                    return Err("release");
                };
                if payload["type"] != "list"
                    || payload.as_object().map(|o| o.len()) != Some(2)
                    || item["type"] != "handle"
                    || item.as_object().map(|o| o.len()) != Some(2)
                {
                    return Err("release");
                }
                let (id, _) = self.buffer(&item["value"])?;
                Pending::Remove(id.to_owned())
            }
            Some("close_scope") => Pending::Close,
            _ => return Err("control"),
        });
        Ok((json!({"type":"null"}), vec![]))
    }
}
impl Handler for Table {
    fn invoke(&mut self, request: &Value, b: &[u8], _: u64) -> Output {
        let op = &request["operation"];
        let scope = &request["scope"];
        if op["namespace"] == "snakepit.resource" {
            return self.control(op, scope);
        }
        // The compiler emits unique exports in ascending name order.
        let name = op["name"].as_str().ok_or("name")?;
        let index = self
            .exports
            .binary_search_by_key(&name, |e| e.name)
            .map_err(|_| "unapproved")?;
        let e = &self.exports[index];
        if op["namespace"] != "rust"
            || op["ref"]["operation_id"] != e.operation
            || op["ref"]["interface_id"] != e.interface
            || op["ref"].as_object().map(|v| v.len()) != Some(2)
        {
            return Err("unapproved");
        }
        if (e.retain || e.borrow) && self.scope.as_ref() != Some(scope) {
            return Err("scope");
        }
        if e.borrow {
            if op["payload"]["type"] != "handle"
                || op["payload"].as_object().map(|o| o.len()) != Some(2)
            {
                return Err("handle");
            }
            let (_, data) = self.buffer(&op["payload"]["value"])?;
            return (e.call)(
                &json!({"type":"bytes","value":{"offset":0,"length":data.len()}}),
                data,
            );
        }
        if e.retain && self.objects.len() >= 32 {
            return Err("limit");
        }
        let (value, raw) = (e.call)(&op["payload"], b)?;
        if !e.retain {
            return Ok((value, raw));
        }
        let mut bytes = [0u8; 16];
        getrandom::fill(&mut bytes).map_err(|_| "random")?;
        let id = format!("{:032x}", u128::from_be_bytes(bytes));
        if self.objects.contains_key(&id) {
            return Err("duplicate");
        }
        let mut h = scope.clone();
        h.as_object_mut().ok_or("scope")?.remove("pool");
        h["scope_id"] = h["id"].take();
        h["scope_generation"] = h
            .as_object_mut()
            .ok_or("scope")?
            .remove("generation")
            .ok_or("generation")?;
        h["kind"] = "buffer".into();
        h["id"] = id.clone().into();
        self.staged = Some(Pending::Put(id, h.clone(), raw));
        Ok((json!({"type":"handle","value":h}), vec![]))
    }
    fn commit(&mut self) {
        match self.staged.take() {
            Some(Pending::Open(scope)) => self.scope = Some(scope),
            Some(Pending::Put(id, handle, bytes)) => {
                self.objects.insert(id, (handle, bytes));
            }
            Some(Pending::Remove(id)) => {
                self.objects.remove(&id);
            }
            Some(Pending::Close) => self.close(),
            None => {}
        }
    }
    fn abort(&mut self) {
        self.staged = None
    }
    fn close(&mut self) {
        self.objects.clear();
        self.scope = None;
        self.abort()
    }
}

#[test]
fn reject_invalid_linked_values() {
    assert!(Table::new(&[]).is_err());
    for value in [json!(""), json!({})] {
        assert!(Vec::<i64>::read(&json!({"type":"list","value":value}), &[]).is_err());
    }
    assert!(i64::read(
        &json!({"type":"integer","value":"9223372036854775808"}),
        &[]
    )
    .is_err());
    assert!(f64::INFINITY.write().is_err());
}
