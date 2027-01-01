pub use serde_json::Value as Json;
use serde_json::{json, Value};
use snakepit_wire::{
    CleanupReason, CleanupResult, Handler, HandlerError, HandlerResult, Result, SessionContext,
};
use std::collections::{BTreeMap, BTreeSet};
use std::panic::{catch_unwind, AssertUnwindSafe};
pub type Output = HandlerResult<(Value, Vec<u8>)>;

const LIMIT: &str = "conversion limit";

/// One direction of an invocation owns one shared cumulative conversion budget.
#[derive(Debug, Clone)]
pub struct Budget {
    nodes: usize,
    bytes: usize,
    depth: usize,
    max_depth: usize,
}
impl Default for Budget {
    fn default() -> Self {
        Self {
            nodes: 10_000,
            bytes: 1_048_576,
            depth: 0,
            max_depth: 32,
        }
    }
}
impl Budget {
    pub fn new(nodes: usize, bytes: usize, max_depth: usize) -> Result<Self> {
        if nodes == 0 || nodes > 10_000 || bytes == 0 || bytes > 1_048_576 || max_depth > 32 {
            return Err(LIMIT);
        }
        Ok(Self {
            nodes,
            bytes,
            depth: 0,
            max_depth,
        })
    }
    pub fn node(&mut self, bytes: usize) -> Result<()> {
        if self.depth > self.max_depth || self.nodes == 0 {
            return Err(LIMIT);
        }
        self.nodes -= 1;
        self.payload(bytes)
    }
    pub fn payload(&mut self, bytes: usize) -> Result<()> {
        self.bytes = self.bytes.checked_sub(bytes).ok_or(LIMIT)?;
        Ok(())
    }
    pub fn remaining_bytes(&self) -> usize {
        self.bytes
    }
    pub fn children(&self, count: usize) -> Result<()> {
        if count > self.nodes {
            Err(LIMIT)
        } else {
            Ok(())
        }
    }
    fn nested<T, E>(
        &mut self,
        f: impl FnOnce(&mut Self) -> std::result::Result<T, E>,
    ) -> std::result::Result<T, E> {
        self.depth += 1;
        let result = f(self);
        self.depth -= 1;
        result
    }
}
struct CappedString(String);
impl std::fmt::Write for CappedString {
    fn write_str(&mut self, value: &str) -> std::fmt::Result {
        let mut end = value.len().min(4096usize.saturating_sub(self.0.len()));
        while !value.is_char_boundary(end) {
            end -= 1;
        }
        self.0.push_str(&value[..end]);
        if end < value.len() {
            Err(std::fmt::Error)
        } else {
            Ok(())
        }
    }
}
fn bounded_format(args: std::fmt::Arguments<'_>) -> String {
    use std::fmt::Write;
    let mut sink = CappedString(String::with_capacity(4096));
    let _ = sink.write_fmt(args);
    sink.0
}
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
        bounded_format(format_args!("{}", self.0))
    }
}
pub trait FormatDebug {
    fn format_err(self) -> String;
}
impl<E: std::fmt::Debug> FormatDebug for &ErrorFmt<'_, E> {
    fn format_err(self) -> String {
        bounded_format(format_args!("{:?}", self.0))
    }
}
pub trait FormatFallback {
    fn format_err(self) -> String;
}
impl<E> FormatFallback for ErrorFmt<'_, E> {
    fn format_err(self) -> String {
        bounded_format(format_args!(
            "foreign error: {}",
            std::any::type_name::<E>()
        ))
    }
}
fn identifier(text: &str) -> bool {
    !text.is_empty()
        && text.len() <= 64
        && text
            .bytes()
            .enumerate()
            .all(|(i, b)| b == b'_' || b.is_ascii_alphabetic() || (i != 0 && b.is_ascii_digit()))
}
fn digest(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}
fn refusal(reason: &'static str) -> HandlerError {
    HandlerError::Refused(
        json!({"code":"invalid_arguments", "message":reason, "details":{"type":"map","value":[]}}),
    )
}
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
    fn read(v: &Value, bytes: &[u8], budget: &mut Budget) -> Result<Self>;
    fn write(self, budget: &mut Budget) -> Output;
}
impl CopyValue for () {
    fn read(v: &Value, _: &[u8], budget: &mut Budget) -> Result<Self> {
        budget.node(0)?;
        if *v == json!({"type":"null"}) {
            Ok(())
        } else {
            Err("unit")
        }
    }
    fn write(self, budget: &mut Budget) -> Output {
        budget.node(0)?;
        Ok((json!({"type":"null"}), vec![]))
    }
}
impl CopyValue for bool {
    fn read(v: &Value, _: &[u8], budget: &mut Budget) -> Result<Self> {
        budget.node(1)?;
        if v["type"] != "boolean" {
            return Err("type");
        }
        v["value"].as_bool().ok_or("boolean")
    }
    fn write(self, budget: &mut Budget) -> Output {
        budget.node(1)?;
        Ok((json!({"type":"boolean","value":self}), vec![]))
    }
}
impl CopyValue for f64 {
    fn read(v: &Value, _: &[u8], budget: &mut Budget) -> Result<Self> {
        budget.node(8)?;
        if v["type"] != "float" {
            return Err("type");
        }
        v["value"].as_f64().filter(|v| v.is_finite()).ok_or("float")
    }
    fn write(self, budget: &mut Budget) -> Output {
        budget.node(8)?;
        if !self.is_finite() {
            return Err(HandlerError::InvalidResult("nonfinite float".into()));
        }
        Ok((json!({"type":"float","value":self}), vec![]))
    }
}
impl CopyValue for f32 {
    fn read(v: &Value, bytes: &[u8], budget: &mut Budget) -> Result<Self> {
        let value = f64::read(v, bytes, budget)? as f32;
        if value.is_finite() {
            Ok(value)
        } else {
            Err("binary32 overflow")
        }
    }
    fn write(self, budget: &mut Budget) -> Output {
        f64::from(self).write(budget)
    }
}
macro_rules! impl_int_copy { ($($ty:ty),*) => { $(impl CopyValue for $ty {
    fn read(v: &Value, _: &[u8], budget: &mut Budget) -> Result<Self> {
        budget.node(8)?; if v["type"] != "integer" { return Err("type"); }
        let text = v["value"].as_str().filter(|s| s.len() <= 20).ok_or("int")?;
        text.parse::<$ty>().ok().filter(|n| n.to_string() == text).ok_or("int")
    }
    fn write(self, budget: &mut Budget) -> Output { budget.node(8)?; Ok((json!({"type":"integer","value":self.to_string()}), vec![])) }
})* }; }
impl_int_copy!(i8, i16, i32, i64, isize, u8, u16, u32, u64, usize);
pub fn text<'a>(v: &'a Value, budget: &mut Budget) -> Result<&'a str> {
    if v["type"] != "string" {
        return Err("type");
    }
    let s = v["value"].as_str().ok_or("text")?;
    budget.node(s.len())?;
    Ok(s)
}
pub fn text_with<'a>(v: &'a Value, _: &[u8], budget: &mut Budget) -> Result<&'a str> {
    text(v, budget)
}
pub fn byte_slice<'b>(v: &Value, bytes: &'b [u8], budget: &mut Budget) -> Result<&'b [u8]> {
    let s = snakepit_wire::byte_slice(v, bytes)?;
    budget.node(s.len())?;
    Ok(s)
}
impl CopyValue for String {
    fn read(v: &Value, _: &[u8], budget: &mut Budget) -> Result<Self> {
        text(v, budget).map(str::to_owned)
    }
    fn write(self, budget: &mut Budget) -> Output {
        budget.node(self.len())?;
        Ok((json!({"type":"string","value":self}), vec![]))
    }
}
impl CopyValue for Vec<u8> {
    fn read(v: &Value, bytes: &[u8], budget: &mut Budget) -> Result<Self> {
        Ok(byte_slice(v, bytes, budget)?.to_vec())
    }
    fn write(self, budget: &mut Budget) -> Output {
        budget.node(self.len())?;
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
                if let Some(offset) = map
                    .get("value")
                    .and_then(|v| v.get("offset"))
                    .and_then(Value::as_u64)
                {
                    map["value"]["offset"] = json!(offset + base as u64);
                }
            } else {
                for child in map.values_mut() {
                    shift_byte_offsets(child, base);
                }
            }
        }
        Value::Array(items) => {
            for child in items {
                shift_byte_offsets(child, base);
            }
        }
        _ => {}
    }
}
fn append_output(encoded: &mut Vec<Value>, raw: &mut Vec<u8>, output: Output) -> HandlerResult<()> {
    let (mut value, bytes) = output?;
    if raw
        .len()
        .checked_add(bytes.len())
        .filter(|n| *n <= 1_048_576)
        .is_none()
    {
        return Err("raw bytes".into());
    }
    shift_byte_offsets(&mut value, raw.len());
    raw.extend_from_slice(&bytes);
    encoded.push(value);
    Ok(())
}
pub fn read_list_with<'v, 'b, T, F>(
    v: &'v Value,
    bytes: &'b [u8],
    budget: &mut Budget,
    mut f: F,
) -> Result<Vec<T>>
where
    F: FnMut(&'v Value, &'b [u8], &mut Budget) -> Result<T>,
{
    if v["type"] != "list" {
        return Err("list");
    }
    let items = v["value"].as_array().ok_or("list")?;
    budget.node(0)?;
    budget.children(items.len())?;
    budget.nested(|budget| items.iter().map(|v| f(v, bytes, budget)).collect())
}
pub fn read_list<T: CopyValue>(v: &Value, bytes: &[u8], budget: &mut Budget) -> Result<Vec<T>> {
    read_list_with(v, bytes, budget, T::read)
}
pub fn write_list_with<T, F>(items: Vec<T>, budget: &mut Budget, mut f: F) -> Output
where
    F: FnMut(T, &mut Budget) -> Output,
{
    budget.node(0)?;
    budget.children(items.len())?;
    budget.nested(|budget| {
        let mut encoded = Vec::with_capacity(items.len());
        let mut raw = Vec::new();
        for item in items {
            append_output(&mut encoded, &mut raw, f(item, budget))?;
        }
        Ok((json!({"type":"list","value":encoded}), raw))
    })
}
pub fn write_list<T: CopyValue>(items: Vec<T>, budget: &mut Budget) -> Output {
    write_list_with(items, budget, CopyValue::write)
}
pub fn read_option_with<'v, 'b, T, F>(
    v: &'v Value,
    bytes: &'b [u8],
    budget: &mut Budget,
    f: F,
) -> Result<Option<T>>
where
    F: FnOnce(&'v Value, &'b [u8], &mut Budget) -> Result<T>,
{
    if v["type"] == "null" {
        <()>::read(v, bytes, budget)?;
        Ok(None)
    } else {
        Ok(Some(f(v, bytes, budget)?))
    }
}
pub fn read_option<T: CopyValue>(
    v: &Value,
    bytes: &[u8],
    budget: &mut Budget,
) -> Result<Option<T>> {
    read_option_with(v, bytes, budget, T::read)
}
pub fn write_option_with<T, F>(item: Option<T>, budget: &mut Budget, f: F) -> Output
where
    F: FnOnce(T, &mut Budget) -> Output,
{
    match item {
        None => ().write(budget),
        Some(value) => f(value, budget),
    }
}
pub fn write_option<T: CopyValue>(item: Option<T>, budget: &mut Budget) -> Output {
    write_option_with(item, budget, CopyValue::write)
}
pub fn read_map_with<'v, 'b, T, F>(
    v: &'v Value,
    bytes: &'b [u8],
    budget: &mut Budget,
    mut f: F,
) -> Result<BTreeMap<String, T>>
where
    F: FnMut(&'v Value, &'b [u8], &mut Budget) -> Result<T>,
{
    if v["type"] != "map" {
        return Err("map");
    }
    let entries = v["value"].as_array().ok_or("map")?;
    budget.node(0)?;
    budget.children(entries.len().checked_mul(2).ok_or("map limit")?)?;
    budget.nested(|budget| {
        let mut result = BTreeMap::new();
        for entry in entries {
            let pair = entry
                .as_array()
                .filter(|a| a.len() == 2)
                .ok_or("map pair")?;
            let key = pair[0].as_str().ok_or("key")?;
            budget.node(key.len())?;
            if result.contains_key(key) {
                return Err("duplicate key");
            }
            let item = f(&pair[1], bytes, budget)?;
            result.insert(key.to_owned(), item);
        }
        Ok(result)
    })
}
pub fn read_hash_map_with<'v, 'b, T, F>(
    v: &'v Value,
    bytes: &'b [u8],
    budget: &mut Budget,
    f: F,
) -> Result<std::collections::HashMap<String, T>>
where
    F: FnMut(&'v Value, &'b [u8], &mut Budget) -> Result<T>,
{
    Ok(read_map_with(v, bytes, budget, f)?.into_iter().collect())
}
pub fn write_map_with<T, I, F>(entries: I, budget: &mut Budget, mut f: F) -> Output
where
    I: IntoIterator<Item = (String, T)>,
    F: FnMut(T, &mut Budget) -> Output,
{
    budget.node(0)?;
    budget.nested(|budget| {
        let mut encoded = Vec::new();
        let mut raw = Vec::new();
        for (key, value) in entries {
            budget.children(2)?;
            budget.node(key.len())?;
            let (mut child, bytes) = f(value, budget)?;
            if raw
                .len()
                .checked_add(bytes.len())
                .filter(|n| *n <= 1_048_576)
                .is_none()
            {
                return Err("raw bytes".into());
            }
            shift_byte_offsets(&mut child, raw.len());
            raw.extend_from_slice(&bytes);
            encoded.push(json!([key, child]));
        }
        encoded.sort_by(|a, b| a[0].as_str().cmp(&b[0].as_str()));
        if encoded.windows(2).any(|w| w[0][0] == w[1][0]) {
            return Err("duplicate key".into());
        }
        Ok((json!({"type":"map","value":encoded}), raw))
    })
}
pub fn read_tuple_items<'a>(
    v: &'a Value,
    count: usize,
    budget: &mut Budget,
) -> Result<&'a [Value]> {
    if v["type"] != "list" {
        return Err("tuple");
    }
    let items = v["value"]
        .as_array()
        .filter(|a| a.len() == count)
        .ok_or("tuple arity")?;
    budget.node(0)?;
    budget.children(count)?;
    Ok(items)
}
pub fn read_tuple<T>(budget: &mut Budget, f: impl FnOnce(&mut Budget) -> Result<T>) -> Result<T> {
    budget.nested(f)
}
pub fn write_tuple<T>(
    count: usize,
    budget: &mut Budget,
    f: impl FnOnce(&mut Budget) -> HandlerResult<T>,
) -> HandlerResult<T> {
    budget.node(0)?;
    budget.children(count)?;
    budget.nested(f)
}
pub fn tuple_output(parts: Vec<Output>) -> Output {
    let mut encoded = Vec::with_capacity(parts.len());
    let mut raw = Vec::new();
    for part in parts {
        append_output(&mut encoded, &mut raw, part)?;
    }
    Ok((json!({"type":"list","value":encoded}), raw))
}
/// Foreign output may fill at most this already-reserved byte allocation.
pub struct BoundedWriter {
    bytes: Vec<u8>,
    position: usize,
    limit: usize,
}
impl BoundedWriter {
    pub fn new(limit: usize) -> Self {
        let limit = limit.min(1_048_576);
        Self {
            bytes: Vec::with_capacity(limit),
            position: 0,
            limit,
        }
    }
    pub fn into_inner(self) -> Vec<u8> {
        self.bytes
    }
}
impl std::io::Write for BoundedWriter {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        let end = self
            .position
            .checked_add(bytes.len())
            .filter(|n| *n <= self.limit)
            .ok_or_else(|| {
                std::io::Error::new(std::io::ErrorKind::InvalidData, "bounded output limit")
            })?;
        if end > self.bytes.len() {
            self.bytes.resize(end, 0);
        }
        self.bytes[self.position..end].copy_from_slice(bytes);
        self.position = end;
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}
impl std::io::Seek for BoundedWriter {
    fn seek(&mut self, seek: std::io::SeekFrom) -> std::io::Result<u64> {
        let next = match seek {
            std::io::SeekFrom::Start(n) => i128::from(n),
            std::io::SeekFrom::End(n) => self.bytes.len() as i128 + i128::from(n),
            std::io::SeekFrom::Current(n) => self.position as i128 + i128::from(n),
        };
        if next < 0 || next > self.limit as i128 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "bounded output seek",
            ));
        }
        self.position = next as usize;
        Ok(self.position as u64)
    }
}
pub fn bounded_read(mut reader: impl std::io::Read, limit: usize, budget: &mut Budget) -> Output {
    if limit > 1_048_576 || limit > budget.bytes {
        return Err(HandlerError::Foreign(LIMIT.into()));
    }
    let mut bytes = vec![0u8; limit];
    let mut offset = 0;
    while offset < limit {
        match reader.read(&mut bytes[offset..]) {
            Ok(0) => break,
            Ok(n) if n <= limit - offset => offset += n,
            Ok(_) => return Err(HandlerError::InvalidResult("reader contract".into())),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return Err(HandlerError::Foreign("reader failed".into())),
        }
    }
    if offset == limit {
        let mut probe = [0u8; 1];
        loop {
            match reader.read(&mut probe) {
                Ok(0) => break,
                Ok(_) => return Err(HandlerError::Foreign("reader output limit".into())),
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => return Err(HandlerError::Foreign("reader failed".into())),
            }
        }
    }
    bytes.truncate(offset);
    bytes.write(budget)
}
pub fn read_record_map<'a>(
    v: &'a Value,
    budget: &mut Budget,
) -> Result<BTreeMap<&'a str, &'a Value>> {
    if v["type"] != "map" {
        return Err("record");
    }
    let pairs = v["value"].as_array().ok_or("record")?;
    budget.node(0)?;
    budget.children(pairs.len().checked_mul(2).ok_or("record limit")?)?;
    budget.nested(|budget| {
        let mut fields = BTreeMap::new();
        for pair in pairs {
            let pair = pair.as_array().filter(|a| a.len() == 2).ok_or("pair")?;
            let key = pair[0].as_str().ok_or("key")?;
            budget.node(key.len())?;
            if fields.insert(key, &pair[1]).is_some() {
                return Err("duplicate key");
            }
        }
        Ok(fields)
    })
}
/// Execution context for one guest call, providing fenced access to typed
/// resources and transactional handle retention.
pub struct Context<'a, R: Resource> {
    objects: &'a mut BTreeMap<String, (Value, R)>,
    staged_puts: Vec<(String, Value, R)>,
    mutated: bool,
    effectful: bool,
    limits: Budget,
    reserved: Option<(String, Value)>,
    consumed: Vec<String>,
}

impl<'a, R: Resource> Context<'a, R> {
    pub fn conversion_budget(&self) -> Budget {
        self.limits.clone()
    }
    pub fn enter_foreign(&mut self) {
        self.effectful = true;
    }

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
        self.effectful = true;
        Ok(value)
    }

    /// Consume a handle by moving its owned resource out of the table.
    pub fn take(&mut self, handle_val: &Value, expected_kind: &str) -> Result<R> {
        let (h, id) = Self::check_handle(handle_val, expected_kind)?;
        let expected = &self.objects.get(id).ok_or("stale")?.0;
        if expected != h {
            return Err("fence");
        }
        self.effectful = true;
        self.consumed.push(id.to_owned());
        Ok(self.objects.remove(id).ok_or("stale")?.1)
    }

    /// Stage a new fenced resource handle for publication on commit.
    pub fn retain(&mut self, value: R) -> Output {
        // The table reserved identity/capacity before entering foreign code.
        // A generated handle-returning operation cannot fail here for capacity
        // or entropy after constructing the foreign resource.
        let (id, mut h) = self
            .reserved
            .take()
            .expect("generated retention reservation");
        h["kind"] = value.kind().into();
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
    pub retains: bool,
    pub name: &'static str,
    pub operation: &'static str,
    pub interface: &'static str,
    pub slots: &'static [&'static str],
    pub call: fn(&mut Context<'_, R>, &[&Value], &[u8]) -> Output,
}

enum Pending<R: Resource> {
    Open(Value),
    Put(Vec<(String, Value, R)>),
}

pub struct Table<R: Resource> {
    exports: &'static [Export<R>],
    scope: Option<Value>,
    objects: BTreeMap<String, (Value, R)>,
    staged: Option<Pending<R>>,
    session: SessionContext,
    retired: BTreeSet<String>,
    cleanup: Option<CleanupResult>,
    failed_cleanup: bool,
}

impl<R: Resource> Table<R> {
    pub fn new(exports: &'static [Export<R>], session: SessionContext) -> Result<Self> {
        if exports.is_empty()
            || exports.len() > 4096
            || !exports.windows(2).all(|w| w[0].name < w[1].name)
        {
            return Err("exports must be strictly ordered");
        }
        if session.access_profile() != "contract_bound"
            || exports.iter().any(|e| {
                e.slots.len() > 64
                    || !identifier(e.name)
                    || !digest(e.operation)
                    || !digest(e.interface)
                    || e.slots
                        .iter()
                        .enumerate()
                        .any(|(i, name)| !identifier(name) || e.slots[..i].contains(name))
                    || e.retains && !e.scoped
            })
            || exports.iter().enumerate().any(|(i, e)| {
                exports[..i]
                    .iter()
                    .any(|prior| prior.operation == e.operation && prior.interface == e.interface)
            })
        {
            return Err("unsupported slot count");
        }
        Ok(Self {
            exports,
            scope: None,
            objects: BTreeMap::new(),
            staged: None,
            session,
            retired: BTreeSet::new(),
            cleanup: None,
            failed_cleanup: false,
        })
    }

    fn reservation(&self, retained: bool) -> Result<Option<(String, Value)>> {
        if !retained {
            return Ok(None);
        }
        let scope = self.scope.as_ref().ok_or("scope")?;
        let capacity = self.session.limits()["live_handles"]
            .as_u64()
            .ok_or("handle limit")? as usize;
        if self.objects.len() + self.retired.len() >= capacity.min(32) {
            return Err("handle limit");
        }
        let mut bytes = [0u8; 16];
        getrandom::fill(&mut bytes).map_err(|_| "random")?;
        let id = format!("{:032x}", u128::from_be_bytes(bytes));
        if self.objects.contains_key(&id) || self.retired.contains(&id) {
            return Err("duplicate resource identity");
        }
        let mut h = scope.clone();
        h.as_object_mut().ok_or("scope")?.remove("pool");
        h["scope_id"] = h["id"].take();
        h["scope_generation"] = h
            .as_object_mut()
            .ok_or("scope")?
            .remove("generation")
            .ok_or("generation")?;
        h["id"] = id.clone().into();
        Ok(Some((id, h)))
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
        let mut budget = Budget::new(
            self.session.limits()["value_nodes"]
                .as_u64()
                .ok_or("nodes")? as usize,
            self.session.limits()["value_bytes"]
                .as_u64()
                .ok_or("bytes")? as usize,
            self.session.limits()["value_depth"]
                .as_u64()
                .ok_or("depth")? as usize,
        )?;
        if !op["ref"].is_null() {
            return Err("resource reference".into());
        }
        if op["name"] == "open_scope" && self.scope.is_none() {
            if !scope.is_null() {
                return Err("open scope identity".into());
            }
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
                    "pool" => {
                        let pool = Value::read(value, &[], &mut Budget::new(64, 4096, 4)?)?;
                        if !pool.is_null() && !pool.is_object() {
                            return Err("pool provenance".into());
                        }
                        pool
                    }
                    "generation" if value.as_object().map(|m| m.len()) == Some(2) => {
                        json!(u32::try_from(i64::read(value, &[], &mut budget)?)
                            .map_err(|_| "generation")?)
                    }
                    "authority_id" | "authority_epoch" | "domain_id" | "domain_epoch"
                    | "owner_id" | "id"
                        if value.as_object().map(|m| m.len()) == Some(2) =>
                    {
                        let id = String::read(value, &[], &mut budget)?;
                        if !(1..=256).contains(&id.len()) {
                            return Err("scope id".into());
                        }
                        Value::String(id)
                    }
                    _ => return Err("scope field".into()),
                };
            }
            let fence = self.session.fence();
            if fields["domain_id"] != fence["worker_id"]
                || fields["domain_epoch"] != fence["incarnation_id"]
                || fields["authority_id"] != fence["authority_id"]
                || fields["authority_epoch"] != fence["authority_epoch"]
                || self.session.limits()["scopes"].as_u64().unwrap_or(0) == 0
            {
                return Err("scope fence".into());
            }
            self.staged = Some(Pending::Open(fields));
            return Ok((payload.clone(), vec![]));
        }
        if self.scope.as_ref() != Some(scope) {
            return Err("scope".into());
        }
        match op["name"].as_str() {
            Some("release") => {
                let items = payload["value"].as_array().ok_or("release")?;
                if payload["type"] != "list"
                    || payload.as_object().map(|o| o.len()) != Some(2)
                    || items.len()
                        > self.session.limits()["release_batch_handles"]
                            .as_u64()
                            .unwrap_or(0)
                            .min(32) as usize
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
                self.retire(ids);
            }
            Some("close_scope") => {
                if payload != &json!({"type":"null"}) {
                    return Err("close payload".into());
                }
                self.retire(self.objects.keys().cloned().collect());
                if !self.failed_cleanup {
                    self.scope = None;
                }
            }
            _ => return Err("control".into()),
        }
        if self.failed_cleanup {
            return Err(HandlerError::InvalidResult("cleanup_unresolved".into()));
        }
        Ok((json!({"type":"null"}), vec![]))
    }

    fn retire(&mut self, ids: Vec<String>) {
        for id in ids {
            if let Some((_, value)) = self.objects.remove(&id) {
                self.retired.insert(id.clone());
                if catch_unwind(AssertUnwindSafe(|| drop(value))).is_ok() {
                    self.retired.remove(&id);
                } else {
                    self.failed_cleanup = true;
                }
            }
        }
    }
}

impl<R: Resource> Handler for Table<R> {
    fn invoke(&mut self, request: &Value, b: &[u8], _: u64) -> Output {
        if self.staged.is_some() || self.cleanup.is_some() || self.failed_cleanup {
            return Err(refusal("uncommitted publication"));
        }
        let op = &request["operation"];
        let scope = &request["scope"];
        if op["namespace"] == "snakepit.resource" {
            let result = self.control(op, scope);
            return if result.is_err() && !self.failed_cleanup {
                Err(refusal("invalid resource operation"))
            } else {
                result
            };
        }
        let name = op["name"].as_str().ok_or_else(|| refusal("name"))?;
        let index = self
            .exports
            .binary_search_by_key(&name, |e| e.name)
            .map_err(|_| refusal("unapproved"))?;
        let e = &self.exports[index];
        if op["namespace"] != "rust"
            || op["ref"]["operation_id"] != e.operation
            || op["ref"]["interface_hash"] != e.interface
            || op["ref"].as_object().map(|v| v.len()) != Some(2)
        {
            return Err(refusal("unapproved"));
        }
        if e.scoped && self.scope.as_ref() != Some(scope) {
            return Err(refusal("scope"));
        }
        let payload = &op["payload"];
        if payload["type"] != "slots" {
            return Err(refusal("expected slots"));
        }
        let args = payload["value"]
            .as_array()
            .filter(|a| a.len() == e.slots.len())
            .ok_or_else(|| refusal("argument count"))?;
        if args.iter().any(|pair| {
            pair.as_array()
                .is_none_or(|p| p.len() != 2 || p[0].as_str().is_none())
        }) || !args.windows(2).all(|w| w[0][0].as_str() < w[1][0].as_str())
        {
            return Err(refusal("noncanonical slots"));
        }
        let mut ordered = [&Value::Null; 64];
        for (index, &slot_name) in e.slots.iter().enumerate() {
            let pair = args
                .binary_search_by(|pair| pair[0].as_str().unwrap_or("").cmp(slot_name))
                .map_err(|_| refusal("missing slot"))?;
            ordered[index] = &args[pair][1];
        }
        let reserved = self.reservation(e.retains).map_err(|_| HandlerError::Refused(json!({"code":"resource_limit","message":"resource_limit","details":{"type":"map","value":[]}})))?;
        let mut ctx = Context {
            objects: &mut self.objects,
            staged_puts: Vec::new(),
            mutated: false,
            effectful: false,
            reserved,
            consumed: Vec::new(),
            limits: Budget::new(
                self.session.limits()["value_nodes"]
                    .as_u64()
                    .ok_or("nodes")? as usize,
                self.session.limits()["value_bytes"]
                    .as_u64()
                    .ok_or("bytes")? as usize,
                self.session.limits()["value_depth"]
                    .as_u64()
                    .ok_or("depth")? as usize,
            )?,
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
            Ok(Err(err)) => {
                if !ctx.staged_puts.is_empty() {
                    self.staged = Some(Pending::Put(std::mem::take(&mut ctx.staged_puts)));
                }
                if !ctx.effectful && !ctx.mutated && self.staged.is_none() {
                    Err(HandlerError::Refused(
                        json!({"code":"invalid_arguments","message":"invalid_arguments","details":{"type":"map","value":[]}}),
                    ))
                } else if matches!(err, HandlerError::Protocol(LIMIT)) {
                    // A bounded conversion can fail after the call completed.
                    // Report it without retiring a healthy guest as a broken peer.
                    Err(HandlerError::Foreign(LIMIT.into()))
                } else {
                    Err(err)
                }
            }
            Err(payload) => {
                if !ctx.staged_puts.is_empty() {
                    self.staged = Some(Pending::Put(std::mem::take(&mut ctx.staged_puts)));
                }
                if !ctx.consumed.is_empty() {
                    self.retired.extend(std::mem::take(&mut ctx.consumed));
                    self.failed_cleanup = true;
                }
                let msg = if let Some(s) = payload.downcast_ref::<&str>() {
                    bounded_format(format_args!("panic: {s}"))
                } else if let Some(s) = payload.downcast_ref::<String>() {
                    bounded_format(format_args!("panic: {s}"))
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
            None => {}
        }
    }

    fn abort(&mut self) -> CleanupResult {
        if let Some(Pending::Put(items)) = self.staged.take() {
            for (id, _, value) in items {
                self.retired.insert(id.clone());
                if catch_unwind(AssertUnwindSafe(|| drop(value))).is_ok() {
                    self.retired.remove(&id);
                } else {
                    self.failed_cleanup = true;
                }
            }
        }
        if self.failed_cleanup {
            CleanupResult::Unresolved(CleanupReason::FinalizerFailed)
        } else {
            CleanupResult::Complete
        }
    }

    fn close(&mut self) -> CleanupResult {
        if let Some(result) = &self.cleanup {
            return *result;
        }
        let _ = self.abort();
        self.retire(self.objects.keys().cloned().collect());
        let result = if self.failed_cleanup {
            CleanupResult::Unresolved(CleanupReason::FinalizerFailed)
        } else {
            self.scope = None;
            CleanupResult::Complete
        };
        self.cleanup = Some(result);
        result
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

impl CopyValue for Value {
    fn read(v: &Value, raw: &[u8], budget: &mut Budget) -> Result<Self> {
        match v["type"].as_str() {
            Some("null") => {
                <()>::read(v, raw, budget)?;
                Ok(Value::Null)
            }
            Some("integer") => Ok(i64::read(v, raw, budget)?.into()),
            Some("float") => Ok(f64::read(v, raw, budget)?.into()),
            Some("string") => Ok(String::read(v, raw, budget)?.into()),
            Some("boolean") => Ok(bool::read(v, raw, budget)?.into()),
            Some("list") => Ok(Value::Array(read_list_with(v, raw, budget, Self::read)?)),
            Some("map") => Ok(Value::Object(
                read_map_with(v, raw, budget, Self::read)?
                    .into_iter()
                    .collect(),
            )),
            _ => Err("expected JSON value"),
        }
    }
    fn write(self, budget: &mut Budget) -> Output {
        match self {
            Value::Null => ().write(budget),
            Value::Bool(v) => v.write(budget),
            Value::String(v) => v.write(budget),
            Value::Number(v) if v.is_f64() => v.as_f64().ok_or("float")?.write(budget),
            Value::Number(v) => v.as_i64().ok_or("integer range")?.write(budget),
            Value::Array(v) => write_list_with(v, budget, Self::write),
            Value::Object(v) => write_map_with(v, budget, Self::write),
        }
    }
}
pub fn write_static_str(value: &str, budget: &mut Budget) -> Output {
    budget.node(value.len())?;
    Ok((json!({"type":"string","value":value}), vec![]))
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
        let bytes = Vec::<u8>::read(args[0], raw, &mut ctx.conversion_budget())?;
        ctx.enter_foreign();
        ctx.retain(TestSlot::Buf(bytes))
    }

    fn make_counter(ctx: &mut Context<'_, TestSlot>, args: &[&Value], raw: &[u8]) -> Output {
        let start = u64::read(args[0], raw, &mut ctx.conversion_budget())?;
        ctx.enter_foreign();
        ctx.retain(TestSlot::Counter(start))
    }

    fn add_counter(ctx: &mut Context<'_, TestSlot>, args: &[&Value], raw: &[u8]) -> Output {
        let mut output = ctx.conversion_budget();
        let delta = u64::read(args[1], raw, &mut ctx.conversion_budget())?;
        let TestSlot::Counter(c) = ctx.borrow_mut(args[0], "counter")? else {
            return Err("kind".into());
        };
        *c += delta;
        assert_ne!(delta, 99, "panic after mutation");
        (*c).write(&mut output)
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
        ctx.enter_foreign();
        ctx.retain(TestSlot::Buf(merged))
    }

    fn finish_counter(ctx: &mut Context<'_, TestSlot>, args: &[&Value], _: &[u8]) -> Output {
        let TestSlot::Counter(val) = ctx.take(args[0], "counter")? else {
            return Err("kind".into());
        };
        val.write(&mut ctx.conversion_budget())
    }

    fn boom(_: &mut Context<'_, TestSlot>, _: &[&Value], _: &[u8]) -> Output {
        panic!("deliberate test panic");
    }

    static EXPORTS: &[Export<TestSlot>] = &[
        Export {
            scoped: true,
            name: "add_counter",
            retains: false,
            operation: "1111111111111111111111111111111111111111111111111111111111111111",
            interface: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            slots: &["self", "delta"],
            call: add_counter,
        },
        Export {
            scoped: false,
            name: "boom",
            retains: false,
            operation: "2222222222222222222222222222222222222222222222222222222222222222",
            interface: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            slots: &[],
            call: boom,
        },
        Export {
            scoped: true,
            name: "concat_bufs",
            retains: true,
            operation: "3333333333333333333333333333333333333333333333333333333333333333",
            interface: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            slots: &["a", "b"],
            call: concat_bufs,
        },
        Export {
            scoped: true,
            name: "finish_counter",
            retains: false,
            operation: "4444444444444444444444444444444444444444444444444444444444444444",
            interface: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            slots: &["self"],
            call: finish_counter,
        },
        Export {
            scoped: true,
            name: "make_buf",
            retains: true,
            operation: "5555555555555555555555555555555555555555555555555555555555555555",
            interface: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            slots: &["data"],
            call: make_buf,
        },
        Export {
            scoped: true,
            name: "make_counter",
            retains: true,
            operation: "6666666666666666666666666666666666666666666666666666666666666666",
            interface: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            slots: &["start"],
            call: make_counter,
        },
    ];

    fn scope() -> Value {
        json!({"authority_id":"a","authority_epoch":"11111111111111111111111111111111","domain_id":"w",
               "domain_epoch":"22222222222222222222222222222222","id":"s","owner_id":"o","generation":0,"pool":null})
    }

    fn context() -> SessionContext {
        let limits: serde_json::Map<String, Value> = snakepit_wire::context::LIMITS
            .iter()
            .map(|(key, value)| ((*key).into(), (*value).into()))
            .collect();
        SessionContext::new(json!({"fence":{"worker_id":"w","authority_id":"a","authority_epoch":"11111111111111111111111111111111","domain_epoch":"22222222222222222222222222222222","incarnation_id":"22222222222222222222222222222222","session_id":"33333333333333333333333333333333","custody_ref":null},
            "release_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","deployment_sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","codec_version":3,"guest_protocol":4,"access_profile":"contract_bound",
            "session_principal":{"kind":"local_host","subject":"application","tenant":null,"delegation_id":null},"capabilities":{"copied":true,"serial":true,"scoped_buffer":true},"limits":limits})).unwrap()
    }

    fn call_req(name: &str, slots: Value) -> Value {
        let export = EXPORTS.iter().find(|entry| entry.name == name).unwrap();
        json!({
            "scope": scope(),
            "operation": {
                "namespace": "rust",
                "name": name,
                "ref": {"operation_id": export.operation, "interface_hash": export.interface},
                "payload": {"type": "slots", "value": slots}
            }
        })
    }

    #[test]
    fn multi_handle_borrow_mut_consume_and_panic_isolation() {
        let mut t = Table::new(EXPORTS, context()).unwrap();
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
                staged_puts: vec![],
                mutated: false,
                effectful: false,
                reserved: None,
                consumed: Vec::new(),
                limits: Budget::default(),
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
        assert!(Table::<TestSlot>::new(&[], context()).is_err());
        assert!(i64::read(
            &json!({"type":"integer","value":"9223372036854775808"}),
            &[],
            &mut Budget::default()
        )
        .is_err());
        assert_eq!(
            u64::read(
                &json!({"type":"integer","value":"18446744073709551615"}),
                &[],
                &mut Budget::default()
            )
            .unwrap(),
            u64::MAX
        );
        assert!(f64::INFINITY.write(&mut Budget::default()).is_err());
        let (tuple, raw) = write_tuple(2, &mut Budget::default(), |budget| {
            tuple_output(vec![vec![9u8].write(budget), vec![1u8, 2].write(budget)])
        })
        .unwrap();
        assert_eq!(raw, vec![9, 1, 2]);
        assert_eq!(
            byte_slice(&tuple["value"][1], &raw, &mut Budget::default()).unwrap(),
            &[1, 2]
        );
        assert!(read_record_map(
            &json!({"type":"map","value":[["x",1],["x",2]]}),
            &mut Budget::default()
        )
        .is_err());
    }

    #[test]
    fn compositional_recursive_codecs_roundtrip() {
        let orig: Vec<Option<i32>> = vec![Some(-7), None, Some(42)];
        let (wire, raw) = write_list_with(orig.clone(), &mut Budget::default(), |opt, budget| {
            write_option_with(opt, budget, CopyValue::write)
        })
        .unwrap();
        let decoded = read_list_with(&wire, &raw, &mut Budget::default(), |v, b, budget| {
            read_option_with(v, b, budget, i32::read)
        })
        .unwrap();
        assert_eq!(decoded, orig);
        let mut map = BTreeMap::new();
        map.insert("b".to_owned(), vec![vec![1u8, 2], vec![3u8]]);
        map.insert("a".to_owned(), vec![vec![9u8, 8, 7]]);
        let (wire, raw) = write_map_with(map.clone(), &mut Budget::default(), |items, budget| {
            write_list_with(items, budget, CopyValue::write)
        })
        .unwrap();
        assert_eq!(raw, vec![9, 8, 7, 1, 2, 3]);
        let decoded = read_map_with(&wire, &raw, &mut Budget::default(), |v, b, budget| {
            read_list_with(v, b, budget, Vec::<u8>::read)
        })
        .unwrap();
        assert_eq!(decoded, map);
        let decoded_hm = read_hash_map_with(&wire, &raw, &mut Budget::default(), |v, b, budget| {
            read_list_with(v, b, budget, Vec::<u8>::read)
        })
        .unwrap();
        assert_eq!(decoded_hm.get("a"), Some(&vec![vec![9u8, 8, 7]]));
        let (tw, tr) = write_tuple(3, &mut Budget::default(), |budget| {
            tuple_output(vec![
                (-12isize).write(budget),
                99usize.write(budget),
                vec![5u8, 6].write(budget),
            ])
        })
        .unwrap();
        let mut budget = Budget::default();
        let items = read_tuple_items(&tw, 3, &mut budget).unwrap();
        read_tuple(&mut budget, |budget| {
            assert_eq!(isize::read(&items[0], &tr, budget)?, -12);
            assert_eq!(usize::read(&items[1], &tr, budget)?, 99);
            assert_eq!(byte_slice(&items[2], &tr, budget)?, &[5, 6]);
            Ok(())
        })
        .unwrap();
        assert!(read_tuple_items(&tw, 2, &mut Budget::default()).is_err());
        let null = json!({"type":"null"});
        let (bw, br) = vec![10u8, 20, 30].write(&mut Budget::default()).unwrap();
        let opt: Option<&[u8]> =
            read_option_with(&bw, &br, &mut Budget::default(), byte_slice).unwrap();
        assert_eq!(opt, Some(&[10u8, 20, 30][..]));
        assert!(
            read_option_with(&null, &[], &mut Budget::default(), byte_slice)
                .unwrap()
                .is_none()
        );
        let (sw, sr) = "hello".to_owned().write(&mut Budget::default()).unwrap();
        assert_eq!(
            read_option_with(&sw, &sr, &mut Budget::default(), text_with).unwrap(),
            Some("hello")
        );
        assert!(
            read_option_with(&null, &[], &mut Budget::default(), text_with)
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn cumulative_budget_rejects_before_second_child_conversion() {
        use std::cell::Cell;
        let seen = Cell::new(0);
        let mut budget = Budget::new(100, 8, 32).unwrap();
        let result = write_list_with(vec![1i64, 2], &mut budget, |value, budget| {
            budget.node(8)?;
            seen.set(seen.get() + 1);
            Ok((json!({"type":"integer","value":value.to_string()}), vec![]))
        });
        assert!(result.is_err());
        assert_eq!(seen.get(), 1);
        let wire = json!({"type":"map","value":[["abcd",{"type":"string","value":"x"}],["efgh",{"type":"string","value":"y"}]]});
        assert!(read_map_with(
            &wire,
            &[],
            &mut Budget::new(100, 8, 32).unwrap(),
            String::read
        )
        .is_err());
        let deep = json!({"type":"list","value":[{"type":"list","value":[{"type":"null"}]}]});
        assert!(Value::read(&deep, &[], &mut Budget::new(100, 100, 1).unwrap()).is_err());
    }

    #[test]
    fn binary32_uses_native_rounding_signed_zero_and_subnormal() {
        let read = |v| {
            f32::read(
                &json!({"type":"float","value":v}),
                &[],
                &mut Budget::default(),
            )
        };
        assert_eq!(
            read(1.0f64 + 2f64.powi(-24)).unwrap().to_bits(),
            1f32.to_bits()
        );
        assert_eq!(read(-0.0).unwrap().to_bits(), (-0.0f32).to_bits());
        assert_eq!(read(2f64.powi(-149)).unwrap().to_bits(), 1);
        assert!(read(f64::MAX).is_err());
    }

    #[test]
    fn destructor_panic_remains_charged_and_close_is_cached() {
        use std::sync::{
            atomic::{AtomicUsize, Ordering},
            Arc,
        };
        struct Failing(Arc<AtomicUsize>);
        impl Resource for Failing {
            fn kind(&self) -> &'static str {
                "failing"
            }
        }
        impl Drop for Failing {
            fn drop(&mut self) {
                self.0.fetch_add(1, Ordering::SeqCst);
                panic!("finalizer cut");
            }
        }
        fn no_call(_: &mut Context<'_, Failing>, _: &[&Value], _: &[u8]) -> Output {
            Ok((json!({"type":"null"}), vec![]))
        }
        static EMPTY: &[Export<Failing>] = &[Export {
            scoped: false,
            retains: false,
            name: "noop",
            operation: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            interface: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            slots: &[],
            call: no_call,
        }];
        let count = Arc::new(AtomicUsize::new(0));
        let mut table = Table::new(EMPTY, context()).unwrap();
        table.objects.insert(
            "original".into(),
            (json!({"id":"original"}), Failing(count.clone())),
        );
        assert_eq!(
            table.close(),
            CleanupResult::Unresolved(CleanupReason::FinalizerFailed)
        );
        assert_eq!(
            table.close(),
            CleanupResult::Unresolved(CleanupReason::FinalizerFailed)
        );
        assert_eq!(count.load(Ordering::SeqCst), 1);
        assert!(table.retired.contains("original"));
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
