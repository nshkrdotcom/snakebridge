pub use serde_json::Value as Json;
use serde_json::{json, Value};
pub use snakepit_wire::byte_slice;
use snakepit_wire::{Handler, HandlerError, HandlerResult, Result};
use std::collections::BTreeMap;
use std::panic::{catch_unwind, AssertUnwindSafe};

pub type Output = HandlerResult<(Value, Vec<u8>)>;

/// Autoref-specialized error formatting: uses `Display` if implemented,
/// else `Debug` if implemented, else `std::any::type_name::<E>()`.
pub struct ErrorFmt<'a, E>(pub &'a E);

impl<E> Copy for ErrorFmt<'_, E> {}

impl<E> Clone for ErrorFmt<'_, E> {
    fn clone(&self) -> Self {
        *self
    }
}

pub trait FormatDisplay {
    fn format_err(self) -> String;
}

impl<E: std::fmt::Display> FormatDisplay for &&ErrorFmt<'_, E> {
    fn format_err(self) -> String {
        self.0.to_string()
    }
}

pub trait FormatDebug {
    fn format_err(self) -> String;
}

impl<E: std::fmt::Debug> FormatDebug for &ErrorFmt<'_, E> {
    fn format_err(self) -> String {
        format!("{:?}", self.0)
    }
}

pub trait FormatFallback {
    fn format_err(self) -> String;
}

impl<E> FormatFallback for ErrorFmt<'_, E> {
    fn format_err(self) -> String {
        format!("foreign error: {}", std::any::type_name::<E>())
    }
}

/// Any Rust value managed in a guest's fenced resource handle table.
pub trait Resource: Sized + 'static {
    fn kind(&self) -> &'static str;
}

impl Resource for () {
    fn kind(&self) -> &'static str {
        "unit"
    }
}

impl Resource for Vec<u8> {
    fn kind(&self) -> &'static str {
        "buffer"
    }
}

pub trait CopyValue: Sized {
    fn read(v: &Value, b: &[u8]) -> Result<Self>;
    fn write(self) -> Output;
}

impl CopyValue for () {
    fn read(v: &Value, _: &[u8]) -> Result<Self> {
        if v["type"] != "null" {
            return Err("unit");
        }
        Ok(())
    }
    fn write(self) -> Output {
        Ok((json!({"type":"null"}), vec![]))
    }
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

impl CopyValue for f32 {
    fn read(v: &Value, b: &[u8]) -> Result<Self> {
        let val = f64::read(v, b)? as f32;
        if val.is_finite() {
            Ok(val)
        } else {
            Err("float")
        }
    }
    fn write(self) -> Output {
        f64::from(self).write()
    }
}

macro_rules! impl_int_copy {
    ($($ty:ty),*) => {
        $(
            impl CopyValue for $ty {
                fn read(v: &Value, _: &[u8]) -> Result<Self> {
                    if v["type"] != "integer" {
                        return Err("type");
                    }
                    let s = v["value"].as_str().ok_or("int")?;
                    s.parse::<$ty>()
                        .ok()
                        .filter(|i| i.to_string() == s)
                        .ok_or("int")
                }
                fn write(self) -> Output {
                    Ok((json!({"type":"integer","value":self.to_string()}), vec![]))
                }
            }
        )*
    };
}

impl_int_copy!(i8, i16, i32, i64, isize, u8, u16, u32, u64, usize);

pub fn text(value: &Value) -> Result<&str> {
    if value["type"] != "string" {
        return Err("type");
    }
    value["value"].as_str().ok_or("text")
}

pub fn text_with<'v>(value: &'v Value, _: &[u8]) -> Result<&'v str> {
    text(value)
}

impl CopyValue for String {
    fn read(v: &Value, _: &[u8]) -> Result<Self> {
        text(v).map(str::to_owned)
    }
    fn write(self) -> Output {
        if self.len() > 1_048_576 {
            return Err(HandlerError::Foreign(
                "String result exceeds the value limit".into(),
            ));
        }
        Ok((json!({"type":"string","value":self}), vec![]))
    }
}

impl CopyValue for Vec<u8> {
    fn read(v: &Value, b: &[u8]) -> Result<Self> {
        Ok(byte_slice(v, b)?.to_vec())
    }
    fn write(self) -> Output {
        if self.len() > 1_048_576 {
            return Err(HandlerError::Foreign(
                "Buffer result exceeds the value limit".into(),
            ));
        }
        Ok((
            json!({"type":"bytes","value":{"offset":0,"length":self.len()}}),
            self,
        ))
    }
}



fn shift_byte_offsets(v: &mut Value, base: usize) {
    if base == 0 {
        return;
    }
    match v {
        Value::Object(map) => {
            if map.get("type").and_then(Value::as_str) == Some("bytes") {
                if let Some(off) = map
                    .get("value")
                    .and_then(|val| val.get("offset"))
                    .and_then(Value::as_u64)
                {
                    map["value"]["offset"] = json!(off + base as u64);
                }
            } else {
                for child in map.values_mut() {
                    shift_byte_offsets(child, base);
                }
            }
        }
        Value::Array(items) => {
            for item in items {
                shift_byte_offsets(item, base);
            }
        }
        _ => {}
    }
}

pub fn read_list_with<'v, 'b, T, F>(v: &'v Value, b: &'b [u8], mut f: F) -> Result<Vec<T>>
where
    F: FnMut(&'v Value, &'b [u8]) -> Result<T>,
{
    if v["type"] != "list" {
        return Err("list");
    }
    v["value"]
        .as_array()
        .ok_or("list")?
        .iter()
        .map(|x| f(x, b))
        .collect()
}

pub fn read_list<T: CopyValue>(v: &Value, b: &[u8]) -> Result<Vec<T>> {
    read_list_with(v, b, T::read)
}

pub fn write_list_with<T, F>(items: Vec<T>, mut f: F) -> Output
where
    F: FnMut(T) -> Output,
{
    if items.len() > 9_999 {
        return Err(HandlerError::InvalidResult(
            "List result exceeds the value limit".into(),
        ));
    }
    let mut encoded = Vec::with_capacity(items.len());
    let mut raw = Vec::new();
    for item in items {
        let (mut val, bytes) = f(item)?;
        shift_byte_offsets(&mut val, raw.len());
        raw.extend_from_slice(&bytes);
        if raw.len() > 1_048_576 {
            return Err(HandlerError::InvalidResult(
                "List bytes exceed the value limit".into(),
            ));
        }
        encoded.push(val);
    }
    Ok((json!({"type":"list","value":encoded}), raw))
}

pub fn write_list<T: CopyValue>(items: Vec<T>) -> Output {
    write_list_with(items, CopyValue::write)
}

pub fn read_option_with<'v, 'b, T, F>(v: &'v Value, b: &'b [u8], f: F) -> Result<Option<T>>
where
    F: FnOnce(&'v Value, &'b [u8]) -> Result<T>,
{
    if v["type"] == "null" {
        return Ok(None);
    }
    Ok(Some(f(v, b)?))
}

pub fn read_option<T: CopyValue>(v: &Value, b: &[u8]) -> Result<Option<T>> {
    read_option_with(v, b, T::read)
}

pub fn write_option_with<T, F>(item: Option<T>, f: F) -> Output
where
    F: FnOnce(T) -> Output,
{
    match item {
        None => Ok((json!({"type":"null"}), vec![])),
        Some(val) => f(val),
    }
}

pub fn write_option<T: CopyValue>(item: Option<T>) -> Output {
    write_option_with(item, CopyValue::write)
}

pub fn read_map_with<'v, 'b, V, F>(v: &'v Value, b: &'b [u8], mut f: F) -> Result<BTreeMap<String, V>>
where
    F: FnMut(&'v Value, &'b [u8]) -> Result<V>,
{
    if v["type"] != "map" {
        return Err("map");
    }
    let mut out = BTreeMap::new();
    for pair in v["value"].as_array().ok_or("map")? {
        let key = pair[0].as_str().ok_or("key")?.to_owned();
        if out.insert(key, f(&pair[1], b)?).is_some() {
            return Err("duplicate key");
        }
    }
    Ok(out)
}

pub fn read_hash_map_with<'v, 'b, V, F>(
    v: &'v Value,
    b: &'b [u8],
    f: F,
) -> Result<std::collections::HashMap<String, V>>
where
    F: FnMut(&'v Value, &'b [u8]) -> Result<V>,
{
    Ok(read_map_with(v, b, f)?.into_iter().collect())
}

pub fn write_map_with<V, I, F>(entries: I, mut f: F) -> Output
where
    I: IntoIterator<Item = (String, V)>,
    F: FnMut(V) -> Output,
{
    let mut sorted: Vec<(String, V)> = entries.into_iter().collect();
    if sorted.len() > 9_999 {
        return Err(HandlerError::InvalidResult(
            "Map result exceeds the value limit".into(),
        ));
    }
    sorted.sort_by(|a, b| a.0.cmp(&b.0));
    let mut encoded = Vec::with_capacity(sorted.len());
    let mut raw = Vec::new();
    for (k, v) in sorted {
        let (mut val, bytes) = f(v)?;
        shift_byte_offsets(&mut val, raw.len());
        raw.extend_from_slice(&bytes);
        if raw.len() > 1_048_576 {
            return Err(HandlerError::InvalidResult(
                "Map bytes exceed the value limit".into(),
            ));
        }
        encoded.push(json!([k, val]));
    }
    Ok((json!({"type":"map","value":encoded}), raw))
}

pub fn read_tuple_items(v: &Value, expected_len: usize) -> Result<&[Value]> {
    if v["type"] != "list" {
        return Err("tuple");
    }
    let arr = v["value"].as_array().ok_or("tuple")?;
    if arr.len() != expected_len {
        return Err("tuple arity");
    }
    Ok(arr.as_slice())
}

pub fn write_tuple(parts: Vec<Output>) -> Output {
    let mut encoded = Vec::with_capacity(parts.len());
    let mut raw = Vec::new();
    for part in parts {
        let (mut val, bytes) = part?;
        shift_byte_offsets(&mut val, raw.len());
        raw.extend_from_slice(&bytes);
        if raw.len() > 1_048_576 {
            return Err(HandlerError::InvalidResult(
                "Tuple bytes exceed the value limit".into(),
            ));
        }
        encoded.push(val);
    }
    Ok((json!({"type":"list","value":encoded}), raw))
}

pub fn bounded_read(reader: impl std::io::Read, limit: usize) -> Output {
    use std::io::Read;
    let mut bytes = Vec::new();
    reader
        .take(limit as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| HandlerError::Foreign(e.to_string()))?;
    if bytes.len() > limit {
        return Err(HandlerError::Foreign("reader output limit".into()));
    }
    bytes.write()
}

pub fn read_record_map(v: &Value) -> Result<BTreeMap<&str, &Value>> {
    if v["type"] != "map" {
        return Err("record");
    }
    let mut out = BTreeMap::new();
    for pair in v["value"].as_array().ok_or("record")? {
        let key = pair[0].as_str().ok_or("key")?;
        if out.insert(key, &pair[1]).is_some() {
            return Err("duplicate key");
        }
    }
    Ok(out)
}

/// Execution context for one guest call, providing fenced access to typed
/// resources and transactional handle retention.
pub struct Context<'a, R: Resource> {
    objects: &'a mut BTreeMap<String, (Value, R)>,
    scope: Option<&'a Value>,
    staged_puts: Vec<(String, Value, R)>,
    mutated: bool,
}

impl<'a, R: Resource> Context<'a, R> {
    fn check_handle<'b>(
        handle_val: &'b Value,
        expected_kind: &str,
    ) -> Result<(&'b Value, &'b str)> {
        if handle_val["type"] != "handle" || handle_val.as_object().map(|o| o.len()) != Some(2) {
            return Err("handle");
        }
        let h = &handle_val["value"];
        if h["kind"].as_str() != Some(expected_kind) {
            return Err("handle kind");
        }
        let id = h["id"].as_str().ok_or("handle")?;
        Ok((h, id))
    }

    pub fn check_args(&self, handles: &[(&Value, &str, bool)]) -> Result<()> {
        for (i, &(v, kind, exclusive)) in handles.iter().enumerate() {
            self.borrow(v, kind)?;
            if handles[..i]
                .iter()
                .any(|(other, _, x)| (exclusive || *x) && *other == v)
            {
                return Err("exclusive handle alias");
            }
        }
        Ok(())
    }

    pub fn borrow(&self, handle_val: &Value, expected_kind: &str) -> Result<&R> {
        let (h, id) = Self::check_handle(handle_val, expected_kind)?;
        let (expected, value) = self.objects.get(id).ok_or("stale")?;
        if expected != h {
            return Err("fence");
        }
        Ok(value)
    }

    pub fn borrow_mut(&mut self, handle_val: &Value, expected_kind: &str) -> Result<&mut R> {
        let (h, id) = Self::check_handle(handle_val, expected_kind)?;
        let (expected, value) = self.objects.get_mut(id).ok_or("stale")?;
        if expected != h {
            return Err("fence");
        }
        self.mutated = true;
        Ok(value)
    }

    /// Consume a handle by moving its owned resource out of the table.
    pub fn take(&mut self, handle_val: &Value, expected_kind: &str) -> Result<R> {
        let (h, id) = Self::check_handle(handle_val, expected_kind)?;
        let expected = &self.objects.get(id).ok_or("stale")?.0;
        if expected != h {
            return Err("fence");
        }
        Ok(self.objects.remove(id).ok_or("stale")?.1)
    }

    /// Stage a new fenced resource handle for publication on commit.
    pub fn retain(&mut self, value: R) -> Output {
        let scope = self.scope.ok_or("scope")?;
        if self.objects.len() + self.staged_puts.len() >= 32 {
            return Err("limit".into());
        }
        let mut bytes = [0u8; 16];
        getrandom::fill(&mut bytes).map_err(|_| "random")?;
        let id = format!("{:032x}", u128::from_be_bytes(bytes));
        if self.objects.contains_key(&id) || self.staged_puts.iter().any(|(k, _, _)| k == &id) {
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
        h["kind"] = value.kind().into();
        h["id"] = id.clone().into();
        self.staged_puts.push((id, h.clone(), value));
        Ok((json!({"type":"handle","value":h}), vec![]))
    }

    pub fn retain_option(&mut self, value: Option<R>) -> Output {
        match value {
            None => Ok((json!({"type":"null"}), vec![])),
            Some(v) => self.retain(v),
        }
    }
}

pub struct Export<R: Resource> {
    pub scoped: bool,
    pub name: &'static str,
    pub operation: &'static str,
    pub interface: &'static str,
    pub slots: &'static [&'static str],
    pub call: fn(&mut Context<'_, R>, &[&Value], &[u8]) -> Output,
}

enum Pending<R: Resource> {
    Open(Value),
    Put(Vec<(String, Value, R)>),
    Remove(Vec<String>),
    Close,
}

pub struct Table<R: Resource> {
    exports: &'static [Export<R>],
    scope: Option<Value>,
    objects: BTreeMap<String, (Value, R)>,
    staged: Option<Pending<R>>,
}

impl<R: Resource> Table<R> {
    pub fn new(exports: &'static [Export<R>]) -> Result<Self> {
        if exports.is_empty()
            || exports.len() > 4096
            || !exports.windows(2).all(|w| w[0].name < w[1].name)
        {
            return Err("exports must be strictly ordered");
        }
        if exports.iter().any(|e| e.slots.len() > 64) {
            return Err("unsupported slot count");
        }
        Ok(Self {
            exports,
            scope: None,
            objects: BTreeMap::new(),
            staged: None,
        })
    }

    fn verify_handle(&self, handle: &Value) -> Result<&str> {
        let id = handle["id"].as_str().ok_or("handle")?;
        let (key, (expected, _)) = self.objects.get_key_value(id).ok_or("stale")?;
        if expected != handle {
            return Err("fence");
        }
        Ok(key)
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
                    let id = self.verify_handle(&item["value"])?;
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

impl<R: Resource> Handler for Table<R> {
    fn invoke(&mut self, request: &Value, b: &[u8], _: u64) -> Output {
        if self.staged.is_some() {
            return Err("uncommitted publication".into());
        }
        let op = &request["operation"];
        let scope = &request["scope"];
        if op["namespace"] == "snakepit.resource" {
            return self.control(op, scope);
        }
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
        if e.scoped && self.scope.as_ref() != Some(scope) {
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
        for (index, &slot_name) in e.slots.iter().enumerate() {
            let pair = args
                .binary_search_by(|pair| pair[0].as_str().unwrap_or("").cmp(slot_name))
                .map_err(|_| "missing slot")?;
            ordered[index] = &args[pair][1];
        }
        let active_scope = self.scope.as_ref();
        let mut ctx = Context {
            objects: &mut self.objects,
            scope: active_scope,
            staged_puts: Vec::new(),
            mutated: false,
        };
        let outcome = catch_unwind(AssertUnwindSafe(|| {
            (e.call)(&mut ctx, &ordered[..e.slots.len()], b)
        }));
        match outcome {
            Ok(Ok(result)) => {
                if !ctx.staged_puts.is_empty() {
                    self.staged = Some(Pending::Put(ctx.staged_puts));
                }
                Ok(result)
            }
            Ok(Err(err)) => Err(err),
            Err(payload) => {
                let msg = if let Some(s) = payload.downcast_ref::<&str>() {
                    format!("panic: {s}")
                } else if let Some(s) = payload.downcast_ref::<String>() {
                    format!("panic: {s}")
                } else {
                    "panic in foreign Rust call".to_owned()
                };
                if ctx.mutated {
                    Err(HandlerError::InvalidResult(msg))
                } else {
                    Err(HandlerError::Foreign(msg))
                }
            }
        }
    }

    fn commit(&mut self) {
        match self.staged.take() {
            Some(Pending::Open(scope)) => self.scope = Some(scope),
            Some(Pending::Put(items)) => {
                for (id, handle, value) in items {
                    self.objects.insert(id, (handle, value));
                }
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
mod tests {
    use super::*;
    use snakepit_wire::HandlerError;

    enum TestSlot {
        Buf(Vec<u8>),
        Counter(u64),
    }

    impl Resource for TestSlot {
        fn kind(&self) -> &'static str {
            match self {
                Self::Buf(_) => "buffer",
                Self::Counter(_) => "counter",
            }
        }
    }

    fn make_buf(ctx: &mut Context<'_, TestSlot>, args: &[&Value], raw: &[u8]) -> Output {
        let bytes = Vec::<u8>::read(args[0], raw)?;
        ctx.retain(TestSlot::Buf(bytes))
    }

    fn make_counter(ctx: &mut Context<'_, TestSlot>, args: &[&Value], raw: &[u8]) -> Output {
        let start = u64::read(args[0], raw)?;
        ctx.retain(TestSlot::Counter(start))
    }

    fn add_counter(ctx: &mut Context<'_, TestSlot>, args: &[&Value], raw: &[u8]) -> Output {
        let delta = u64::read(args[1], raw)?;
        let TestSlot::Counter(c) = ctx.borrow_mut(args[0], "counter")? else {
            return Err("kind".into());
        };
        *c += delta;
        assert_ne!(delta, 99, "panic after mutation");
        (*c).write()
    }

    fn concat_bufs(ctx: &mut Context<'_, TestSlot>, args: &[&Value], _: &[u8]) -> Output {
        let TestSlot::Buf(a) = ctx.borrow(args[0], "buffer")? else {
            return Err("kind".into());
        };
        let TestSlot::Buf(b) = ctx.borrow(args[1], "buffer")? else {
            return Err("kind".into());
        };
        let mut merged = a.clone();
        merged.extend_from_slice(b);
        ctx.retain(TestSlot::Buf(merged))
    }

    fn finish_counter(ctx: &mut Context<'_, TestSlot>, args: &[&Value], _: &[u8]) -> Output {
        let TestSlot::Counter(val) = ctx.take(args[0], "counter")? else {
            return Err("kind".into());
        };
        val.write()
    }

    fn boom(_: &mut Context<'_, TestSlot>, _: &[&Value], _: &[u8]) -> Output {
        panic!("deliberate test panic");
    }

    static EXPORTS: &[Export<TestSlot>] = &[
        Export {
            scoped: true,
            name: "add_counter",
            operation: "op",
            interface: "if",
            slots: &["self", "delta"],
            call: add_counter,
        },
        Export {
            scoped: false,
            name: "boom",
            operation: "op",
            interface: "if",
            slots: &[],
            call: boom,
        },
        Export {
            scoped: true,
            name: "concat_bufs",
            operation: "op",
            interface: "if",
            slots: &["a", "b"],
            call: concat_bufs,
        },
        Export {
            scoped: true,
            name: "finish_counter",
            operation: "op",
            interface: "if",
            slots: &["self"],
            call: finish_counter,
        },
        Export {
            scoped: true,
            name: "make_buf",
            operation: "op",
            interface: "if",
            slots: &["data"],
            call: make_buf,
        },
        Export {
            scoped: true,
            name: "make_counter",
            operation: "op",
            interface: "if",
            slots: &["start"],
            call: make_counter,
        },
    ];

    fn scope() -> Value {
        json!({"authority_id":"a","authority_epoch":"e","domain_id":"w",
               "domain_epoch":"i","id":"s","owner_id":"o","generation":0,"pool":null})
    }

    fn call_req(name: &str, slots: Value) -> Value {
        json!({
            "scope": scope(),
            "operation": {
                "namespace": "rust",
                "name": name,
                "ref": {"operation_id": "op", "interface_id": "if"},
                "payload": {"type": "slots", "value": slots}
            }
        })
    }

    #[test]
    fn multi_handle_borrow_mut_consume_and_panic_isolation() {
        let mut t = Table::new(EXPORTS).unwrap();
        t.scope = Some(scope());

        // Create two buffers and combine them into a third handle
        let (h1, _) = t
            .invoke(
                &call_req(
                    "make_buf",
                    json!([["data", {"type":"bytes","value":{"offset":0,"length":2}}]]),
                ),
                b"hi",
                1000,
            )
            .unwrap();
        t.commit();
        let (h2, _) = t
            .invoke(
                &call_req(
                    "make_buf",
                    json!([["data", {"type":"bytes","value":{"offset":0,"length":3}}]]),
                ),
                b"!!!",
                1000,
            )
            .unwrap();
        t.commit();
        let (h3, _) = t
            .invoke(
                &call_req("concat_bufs", json!([["a", h1], ["b", h2]])),
                &[],
                1000,
            )
            .unwrap();
        t.commit();
        assert_eq!(t.objects.len(), 3);
        let id3 = h3["value"]["id"].as_str().unwrap();
        let TestSlot::Buf(merged) = &t.objects[id3].1 else {
            panic!("expected buffer");
        };
        assert_eq!(merged, b"hi!!!");

        // Create counter, mutate with &mut self, consume with self
        let (hc, _) = t
            .invoke(
                &call_req(
                    "make_counter",
                    json!([["start", {"type":"integer","value":"10"}]]),
                ),
                &[],
                1000,
            )
            .unwrap();
        t.commit();
        {
            let ctx = Context {
                objects: &mut t.objects,
                scope: None,
                staged_puts: vec![],
                mutated: false,
            };
            let shared = (&hc, "counter", false);
            let exclusive = (&hc, "counter", true);
            assert!(ctx.check_args(&[shared, shared]).is_ok());
            assert!(ctx.check_args(&[shared, exclusive]).is_err());
            assert!(ctx.check_args(&[exclusive, exclusive]).is_err());
            assert!(ctx
                .check_args(&[exclusive, (&json!({}), "counter", false)])
                .is_err());
        }
        let (val, _) = t
            .invoke(
                &call_req(
                    "add_counter",
                    json!([["delta", {"type":"integer","value":"5"}], ["self", hc]]),
                ),
                &[],
                1000,
            )
            .unwrap();
        assert_eq!(val["value"], "15");
        let (final_val, _) = t
            .invoke(
                &call_req("finish_counter", json!([["self", hc]])),
                &[],
                1000,
            )
            .unwrap();
        assert_eq!(final_val["value"], "15");
        // Counter handle is now consumed and stale
        assert!(t
            .invoke(
                &call_req("finish_counter", json!([["self", hc]])),
                &[],
                1000
            )
            .is_err());

        let (handle, _) = t
            .invoke(
                &call_req(
                    "make_counter",
                    json!([["start", {"type":"integer","value":"1"}]]),
                ),
                &[],
                1000,
            )
            .unwrap();
        t.commit();
        let err = t
            .invoke(
                &call_req(
                    "add_counter",
                    json!([["delta", {"type":"integer","value":"99"}], ["self", handle]]),
                ),
                &[],
                1000,
            )
            .unwrap_err();
        assert!(matches!(err, HandlerError::InvalidResult(_)));

        // Panic is caught cleanly and converted to HandlerError::Foreign
        let err = t
            .invoke(&call_req("boom", json!([])), &[], 1000)
            .unwrap_err();
        assert!(matches!(err, HandlerError::Foreign(msg) if msg.contains("deliberate test panic")));
    }

    #[test]
    fn codecs_and_byte_slice_views() {
        assert!(Table::<TestSlot>::new(&[]).is_err());
        assert!(i64::read(
            &json!({"type":"integer","value":"9223372036854775808"}),
            &[]
        )
        .is_err());
        assert_eq!(
            u64::read(
                &json!({"type":"integer","value":"18446744073709551615"}),
                &[]
            )
            .unwrap(),
            u64::MAX
        );
        assert!(f64::INFINITY.write().is_err());
        let (tuple, raw) = write_tuple(vec![vec![9u8].write(), vec![1u8, 2].write()]).unwrap();
        assert_eq!(raw, vec![9, 1, 2]);
        assert_eq!(byte_slice(&tuple["value"][1], &raw).unwrap(), &[1, 2]);
        let duplicate = json!({"type":"map","value":[["x",1],["x",2]]});
        assert!(read_record_map(&duplicate).is_err());
    }

    #[test]
    fn compositional_recursive_codecs_roundtrip() {
        // Vec<Option<i32>>
        let orig: Vec<Option<i32>> = vec![Some(-7), None, Some(42)];
        let (wire, raw) = write_list_with(orig.clone(), |opt| {
            write_option_with(opt, CopyValue::write)
        })
        .unwrap();
        let decoded = read_list_with(&wire, &raw, |v, b| {
            read_option_with(v, b, i32::read)
        })
        .unwrap();
        assert_eq!(decoded, orig);

        // BTreeMap<String, Vec<Vec<u8>>> verifies recursive byte offset shifting inside maps+lists
        let mut map = BTreeMap::new();
        map.insert("b".to_owned(), vec![vec![1u8, 2], vec![3u8]]);
        map.insert("a".to_owned(), vec![vec![9u8, 8, 7]]);
        let (wire, raw) = write_map_with(map.clone(), |items| {
            write_list_with(items, CopyValue::write)
        })
        .unwrap();
        assert_eq!(raw, vec![9, 8, 7, 1, 2, 3]);
        let decoded = read_map_with(&wire, &raw, |v, b| read_list_with(v, b, Vec::<u8>::read))
            .unwrap();
        assert_eq!(decoded, map);
        let decoded_hm =
            read_hash_map_with(&wire, &raw, |v, b| read_list_with(v, b, Vec::<u8>::read)).unwrap();
        assert_eq!(decoded_hm.get("a"), Some(&vec![vec![9u8, 8, 7]]));

        // Tuple input/output with isize and usize
        let (tw, tr) = write_tuple(vec![(-12isize).write(), 99usize.write(), vec![5u8, 6].write()])
            .unwrap();
        let items = read_tuple_items(&tw, 3).unwrap();
        assert_eq!(isize::read(&items[0], &tr).unwrap(), -12);
        assert_eq!(usize::read(&items[1], &tr).unwrap(), 99);
        assert_eq!(byte_slice(&items[2], &tr).unwrap(), &[5, 6]);
        assert!(read_tuple_items(&tw, 2).is_err());

        // Zero-copy borrowed Option<&[u8]> and Option<&str>
        let null_val = json!({"type": "null"});
        let (bw, br) = vec![10u8, 20, 30].write().unwrap();
        let opt_bytes: Option<&[u8]> = read_option_with(&bw, &br, byte_slice).unwrap();
        assert_eq!(opt_bytes, Some(&[10u8, 20, 30][..]));
        let none_bytes: Option<&[u8]> = read_option_with(&null_val, &[], byte_slice).unwrap();
        assert_eq!(none_bytes, None);

        let (sw, sr) = "hello".to_owned().write().unwrap();
        let opt_str: Option<&str> = read_option_with(&sw, &sr, text_with).unwrap();
        assert_eq!(opt_str, Some("hello"));
        let none_str: Option<&str> = read_option_with(&null_val, &[], text_with).unwrap();
        assert_eq!(none_str, None);
    }

    #[test]
    fn error_fmt_autoref_tiers() {
        struct DisplayErr;
        impl std::fmt::Display for DisplayErr {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("nice display error")
            }
        }
        impl std::fmt::Debug for DisplayErr {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("DebugOnly")
            }
        }

        #[derive(Debug)]
        #[allow(dead_code)]
        struct DebugOnlyErr(u32);

        struct OpaqueErr;

        #[allow(clippy::needless_borrow)]
        {
            assert_eq!((&&ErrorFmt(&DisplayErr)).format_err(), "nice display error");
            assert_eq!(
                (&&ErrorFmt(&DebugOnlyErr(7))).format_err(),
                "DebugOnlyErr(7)"
            );
            assert!((&&ErrorFmt(&OpaqueErr)).format_err().contains("OpaqueErr"));
        }
    }
}
