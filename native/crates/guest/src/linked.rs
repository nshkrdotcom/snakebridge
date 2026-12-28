pub use serde_json::Value as Json;
use serde_json::{json, Value};
pub use snakepit_wire::byte_slice;
use snakepit_wire::{Handler, HandlerError, HandlerResult, Result};
type Output = HandlerResult<(Value, Vec<u8>)>;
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
            return Err(HandlerError::InvalidResult(
                "Expected a finite float result".into(),
            ));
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
pub fn text(value: &Value) -> Result<&str> {
    if value["type"] != "string" {
        return Err("type");
    }
    value["value"].as_str().ok_or("text")
}

impl CopyValue for String {
    fn read(v: &Value, _: &[u8]) -> Result<Self> {
        text(v).map(str::to_owned)
    }
    fn write(self) -> Output {
        if self.len() > 1_048_576 {
            return Err(HandlerError::InvalidResult(
                "String result exceeds the value limit".into(),
            ));
        }
        Ok((json!({"type":"string","value":self}), vec![]))
    }
}
impl CopyValue for Vec<u8> {
    // A fenced handle avoids retransmission, but the reviewed ABI still owns
    // Vec<u8>. This is the single required copy at the foreign call boundary.
    fn read(v: &Value, b: &[u8]) -> Result<Self> {
        Ok(byte_slice(v, b)?.to_vec())
    }
    fn write(self) -> Output {
        if self.len() > 1_048_576 {
            return Err(HandlerError::InvalidResult(
                "Buffer result exceeds the value limit".into(),
            ));
        }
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
        if self.len() > 9_999 {
            return Err(HandlerError::InvalidResult(
                "List result exceeds the value limit".into(),
            ));
        }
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
    pub slots: &'static [&'static str],
    pub call: fn(&[&Value], &[u8]) -> Output,
}
use std::collections::BTreeMap;
enum Pending {
    Open(Value),
    Put(String, Value, Vec<u8>),
    Remove(Vec<String>),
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
        if exports.is_empty()
            || exports.len() > 4096
            || !exports.windows(2).all(|w| w[0].name < w[1].name)
        {
            return Err("exports must be strictly ordered");
        }
        if exports
            .iter()
            .any(|e| e.slots.len() > 64 || (e.borrow && (e.retain || e.slots.len() != 1)))
        {
            return Err("unsupported ownership policy");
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
                return Err("scope".into());
            }
            let mut fields = json!({});
            for pair in pairs {
                let [name, value] = pair.as_array().ok_or("scope")?.as_slice() else {
                    return Err("scope".into());
                };
                let key = name.as_str().ok_or("key")?;
                if fields.get(key).is_some() {
                    return Err("duplicate scope field".into());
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
                            return Err("scope id".into());
                        }
                        Value::String(id)
                    }
                    _ => return Err("scope field".into()),
                };
            }
            self.staged = Some(Pending::Open(fields));
            return Ok((payload.clone(), vec![]));
        }
        if self.scope.as_ref() != Some(scope) {
            return Err("scope".into());
        }
        self.staged = Some(match op["name"].as_str() {
            Some("release") => {
                let items = payload["value"].as_array().ok_or("release")?;
                if payload["type"] != "list"
                    || payload.as_object().map(|o| o.len()) != Some(2)
                    || items.len() > 32
                {
                    return Err("release".into());
                }
                let mut ids: Vec<String> = Vec::with_capacity(items.len());
                for item in items {
                    if item["type"] != "handle" || item.as_object().map(|o| o.len()) != Some(2) {
                        return Err("release".into());
                    }
                    let (id, _) = self.buffer(&item["value"])?;
                    if ids.iter().any(|known| known.as_str() == id) {
                        return Err("duplicate release handle".into());
                    }
                    ids.push(id.to_owned());
                }
                Pending::Remove(ids)
            }
            Some("close_scope") => Pending::Close,
            _ => return Err("control".into()),
        });
        Ok((json!({"type":"null"}), vec![]))
    }
}
impl Handler for Table {
    fn invoke(&mut self, request: &Value, b: &[u8], _: u64) -> Output {
        if self.staged.is_some() {
            return Err("uncommitted publication".into());
        }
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
            return Err("unapproved".into());
        }
        if (e.retain || e.borrow) && self.scope.as_ref() != Some(scope) {
            return Err("scope".into());
        }
        let payload = &op["payload"];
        if payload["type"] != "slots" {
            return Err("expected slots".into());
        }
        let args = payload["value"]
            .as_array()
            .filter(|a| a.len() == e.slots.len())
            .ok_or("argument count")?;
        let mut ordered = [&Value::Null; 64];
        for (index, &name) in e.slots.iter().enumerate() {
            let pair = args
                .binary_search_by(|pair| pair[0].as_str().unwrap_or("").cmp(name))
                .map_err(|_| "missing slot")?;
            ordered[index] = &args[pair][1];
        }
        if e.borrow {
            let arg = ordered[0];
            if arg["type"] != "handle" || arg.as_object().map(|o| o.len()) != Some(2) {
                return Err("handle".into());
            }
            let (_, data) = self.buffer(&arg["value"])?;
            return (e.call)(
                &[&json!({"type":"bytes","value":{"offset":0,"length":data.len()}})],
                data,
            );
        }
        if e.retain && self.objects.len() >= 32 {
            return Err("limit".into());
        }
        let (value, raw) = (e.call)(&ordered[..args.len()], b)?;
        if !e.retain {
            return Ok((value, raw));
        }
        if byte_slice(&value, &raw).map(<[u8]>::len) != Ok(raw.len()) {
            return Err(HandlerError::InvalidResult(
                "Invalid retained buffer representation".into(),
            ));
        }
        let mut bytes = [0u8; 16];
        getrandom::fill(&mut bytes).map_err(|_| "random")?;
        let id = format!("{:032x}", u128::from_be_bytes(bytes));
        if self.objects.contains_key(&id) {
            return Err("duplicate".into());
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
            Some(Pending::Remove(ids)) => {
                for id in ids {
                    self.objects.remove(&id);
                }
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

/// Check integer tokens before conversion to f64 or duplicate-key collapse.
/// Leave JSON syntax and string decoding to the selected foreign parser.
pub fn signed_json(data: &mut [u8]) -> HandlerResult<()> {
    let mut i = 0;
    while i < data.len() {
        let start = i;
        i += 1;
        match data[start] {
            b'"' => {
                while i < data.len() {
                    let ch = data[i];
                    i += 1;
                    match ch {
                        b'"' => break,
                        b'\\' => i += 1,
                        _ => {}
                    }
                }
            }
            b'-' | b'0'..=b'9' => {
                let mut float = false;
                while i < data.len() && b"0123456789.eE+-".contains(&data[i]) {
                    float |= matches!(data[i], b'.' | b'e' | b'E');
                    i += 1;
                }
                if !float {
                    let negative = data[start] == b'-';
                    let digits = &data[start + usize::from(negative)..i];
                    let bound = if negative {
                        b"9223372036854775808"
                    } else {
                        b"9223372036854775807"
                    };
                    if digits.len() > 19 || (digits.len() == 19 && digits > bound.as_slice()) {
                        return Err(HandlerError::Foreign("integer range".into()));
                    }
                    if negative && digits == b"0" {
                        // serde_json otherwise materializes integer -0 as a float.
                        data[start] = b' ';
                    }
                }
            }
            _ => {}
        }
    }
    Ok(())
}

fn validate_json(value: &Value) -> HandlerResult<()> {
    fn visit(v: &Value, depth: usize, nodes: &mut usize) -> HandlerResult<usize> {
        if depth > 32 || *nodes == 0 {
            return Err(HandlerError::Foreign("JSON structure limit".into()));
        }
        *nodes -= 1;
        let mut bytes = 0;
        match v {
            Value::Array(items) => {
                for item in items {
                    bytes += visit(item, depth + 1, nodes)?;
                }
            }
            Value::Object(items) => {
                *nodes = nodes
                    .checked_sub(items.len())
                    .ok_or_else(|| HandlerError::Foreign("JSON key limit".into()))?;
                for (key, item) in items {
                    bytes += key.len() + visit(item, depth + 1, nodes)?;
                }
            }
            Value::Number(_) => bytes = 8,
            Value::String(s) => bytes = s.len(),
            Value::Bool(_) => bytes = 1,
            Value::Null => {}
        }
        Ok(bytes)
    }
    if visit(value, 0, &mut 10_000)? > 1_048_576 {
        return Err(HandlerError::Foreign("JSON value limit".into()));
    }
    Ok(())
}

pub fn normalized_json(value: Value) -> Output {
    validate_json(&value)?;
    let text = value.to_string();
    if text.len() > 1_048_576 {
        return Err(HandlerError::Foreign("JSON byte limit".into()));
    }
    text.write()
}

// The wire driver has already checked the aggregate budget, depth and keys.
// A JSON projection admits neither resources nor byte/string coercion.
impl CopyValue for Value {
    fn read(v: &Value, raw: &[u8]) -> Result<Self> {
        let data = &v["value"];
        match v["type"].as_str() {
            Some("null") => Ok(Value::Null),
            Some("integer") => Ok(i64::read(v, raw)?.into()),
            Some("float") => Ok(f64::read(v, raw)?.into()),
            Some("string") => Ok(String::read(v, raw)?.into()),
            Some("boolean") => Ok(bool::read(v, raw)?.into()),
            Some("list") => data
                .as_array()
                .ok_or("list")?
                .iter()
                .map(|x| Self::read(x, raw))
                .collect::<Result<Vec<_>>>()
                .map(Value::Array),
            Some("map") => {
                let mut map = serde_json::Map::new();
                for pair in data.as_array().ok_or("map")? {
                    let key = pair[0].as_str().ok_or("key")?;
                    if map
                        .insert(key.to_owned(), Self::read(&pair[1], raw)?)
                        .is_some()
                    {
                        return Err("duplicate key");
                    }
                }
                Ok(Value::Object(map))
            }
            _ => Err("expected JSON value"),
        }
    }
    fn write(self) -> Output {
        fn tagged(v: Value) -> HandlerResult<Value> {
            let (kind, data) = match v {
                Value::Null => return Ok(json!({"type":"null"})),
                Value::Bool(_) => ("boolean", v),
                Value::Number(ref n) if n.is_f64() => ("float", v),
                Value::Number(n) => (
                    "integer",
                    Value::String(
                        n.as_i64()
                            .ok_or_else(|| HandlerError::Foreign("integer range".into()))?
                            .to_string(),
                    ),
                ),
                Value::String(_) => ("string", v),
                Value::Array(items) => (
                    "list",
                    Value::Array(
                        items
                            .into_iter()
                            .map(tagged)
                            .collect::<HandlerResult<_>>()?,
                    ),
                ),
                Value::Object(items) => (
                    "map",
                    Value::Array(
                        items
                            .into_iter()
                            .map(|(k, v)| Ok(Value::Array(vec![k.into(), tagged(v)?])))
                            .collect::<HandlerResult<_>>()?,
                    ),
                ),
            };
            let mut result = json!({"type":kind});
            result["value"] = data;
            Ok(result)
        }
        validate_json(&self)?;
        Ok((tagged(self)?, vec![]))
    }
}

#[cfg(test)]
mod ownership_tests {
    use super::*;
    use snakepit_wire::HandlerError;

    fn copied(v: &[&Value], raw: &[u8]) -> Output {
        Vec::<u8>::read(v[0], raw)?.write()
    }
    fn invalid_retained(_: &[&Value], _: &[u8]) -> Output {
        Ok((json!({"type":"integer","value":"1"}), vec![1]))
    }
    static BOTH: &[Export] = &[Export {
        retain: true,
        borrow: true,
        name: "both",
        operation: "op",
        interface: "if",
        slots: &["value"],
        call: copied,
    }];
    static COPY: &[Export] = &[Export {
        retain: false,
        borrow: false,
        name: "copy",
        operation: "op",
        interface: "if",
        slots: &["value"],
        call: copied,
    }];
    static BAD: &[Export] = &[Export {
        retain: true,
        borrow: false,
        name: "bad",
        operation: "op",
        interface: "if",
        slots: &["value"],
        call: invalid_retained,
    }];
    static BORROW: &[Export] = &[Export {
        retain: false,
        borrow: true,
        name: "copy",
        operation: "op",
        interface: "if",
        slots: &["value"],
        call: copied,
    }];
    fn scope() -> Value {
        json!({"authority_id":"a","authority_epoch":"e","domain_id":"w",
               "domain_epoch":"i","id":"s","owner_id":"o","generation":0,"pool":null})
    }
    fn table(count: usize) -> (Table, Vec<Value>) {
        let mut t = Table::new(COPY).unwrap();
        t.scope = Some(scope());
        let handles = (0..count)
            .map(|n| {
                let id = n.to_string();
                let handle = json!({"id":id,"kind":"buffer","authority_id":"a",
                "authority_epoch":"e","domain_id":"w","domain_epoch":"i",
                "scope_id":"s","scope_generation":0,"owner_id":"o"});
                t.objects.insert(id, (handle.clone(), vec![7]));
                json!({"type":"handle","value":handle})
            })
            .collect();
        (t, handles)
    }
    fn release(items: Vec<Value>) -> Value {
        json!({"scope":scope(),"operation":{"namespace":"snakepit.resource","name":"release",
              "payload":{"type":"list","value":items}}})
    }
    #[test]
    fn reject_combined_policy_and_invalid_conversion() {
        assert!(Table::new(BOTH).is_err());
        assert!(matches!(
            f64::INFINITY.write(),
            Err(HandlerError::InvalidResult(_))
        ));
        let mut t = Table::new(BAD).unwrap();
        t.scope = Some(scope());
        let request = json!({"scope":scope(),"operation":{"namespace":"rust","name":"bad",
            "ref":{"operation_id":"op","interface_id":"if"},"payload":{"type":"slots","value":[["value",{"type":"integer","value":"1"}]]}}});
        assert!(matches!(
            t.invoke(&request, &[], 1000),
            Err(HandlerError::InvalidResult(_))
        ));
        assert!(t.staged.is_none());
        assert!(t.objects.is_empty());
    }
    #[test]
    fn release_is_validated_then_staged_as_one_set() {
        for count in [0, 1, 2, 32] {
            let (mut t, items) = table(count);
            assert!(t.invoke(&release(items.clone()), &[], 1000).is_ok());
            assert_eq!(t.objects.len(), count);
            t.abort();
            assert_eq!(t.objects.len(), count);
            assert!(t.invoke(&release(items), &[], 1000).is_ok());
            t.commit();
            assert!(t.objects.is_empty());
        }
        let (mut t, items) = table(2);
        let mut missing = items[1].clone();
        missing["value"]["id"] = "missing".into();
        for input in [
            vec![items[0].clone(), items[0].clone()],
            vec![items[0].clone(), missing],
            vec![items[0].clone(); 33],
        ] {
            assert!(t.invoke(&release(input), &[], 1000).is_err());
            assert_eq!(t.objects.len(), 2);
            assert!(t.staged.is_none());
        }
    }
    #[test]
    fn handle_input_preserves_original_object_and_publishes_no_handle() {
        let (mut t, handles) = table(1);
        t.exports = BORROW;
        let request = json!({"scope":scope(),"operation":{"namespace":"rust","name":"copy",
            "ref":{"operation_id":"op","interface_id":"if"},"payload":{"type":"slots","value":[["value",handles[0]]]}}});
        for _ in 0..2 {
            let (value, bytes) = t.invoke(&request, &[], 1000).unwrap();
            assert_eq!(value["type"], "bytes");
            assert_eq!(bytes, vec![7]);
            assert_eq!(t.buffer(&handles[0]["value"]).unwrap().1, &[7]);
            assert_eq!(t.objects.len(), 1);
            assert!(t.staged.is_none());
        }
    }
    #[test]
    fn byte_operands_are_independent_views_until_owned() {
        let bytes = [1, 2, 3, 4];
        let range = |offset: u64, length: u64| json!({"type":"bytes","value":{"offset":offset,"length":length}});
        let view = super::byte_slice(&range(1, 2), &bytes).unwrap();
        assert_eq!(view.as_ptr(), bytes[1..].as_ptr());
        let mut owned = Vec::<u8>::read(&range(1, 2), &bytes).unwrap();
        assert_eq!(owned, [2, 3]);
        owned[0] = 9;
        assert_eq!(view, [2, 3]);
        assert!(Vec::<u8>::read(&range(4, 0), &bytes).unwrap().is_empty());
        for invalid in [
            range(5, 0),
            range(3, 2),
            range(u64::MAX, 1),
            range(0, u64::MAX),
        ] {
            assert!(Vec::<u8>::read(&invalid, &bytes).is_err());
        }
    }
}
