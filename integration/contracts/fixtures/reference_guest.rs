pub fn increment(n: i64) -> i64 { n.saturating_add(1) }
pub fn echo(s: String) -> String { s }
pub mod nested { pub fn invert(value: bool) -> bool { !value } }
