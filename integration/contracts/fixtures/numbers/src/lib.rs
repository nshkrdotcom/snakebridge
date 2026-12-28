mod arithmetic {
    pub fn checked_square(x: i64) -> Result<i64, String> {
        x.checked_mul(x).ok_or_else(|| "overflow".to_owned())
    }
}
mod exports {
    pub use super::arithmetic::checked_square as squared;
}
pub use crate::exports::squared as square;
pub fn order(mut xs: Vec<i64>) -> Vec<i64> {
    xs.sort_unstable();
    xs
}
pub fn invert(mut xs: Vec<u8>) -> Vec<u8> {
    for x in &mut xs {
        *x = !*x
    }
    xs
}
pub fn retain(mut bytes: Vec<u8>) -> Vec<u8> {
    bytes.reverse();
    bytes
}
pub fn join(mut left: Vec<u8>, separator: &str, right: &[u8]) -> Result<Vec<u8>, String> {
    left.extend_from_slice(separator.as_bytes());
    left.extend_from_slice(right);
    Ok(left)
}
pub fn size(bytes: &[u8]) -> i64 {
    bytes.len() as i64
}
// The diagnostic byte is observed through real custody. A nonempty marker
// additionally records an effect that can be checked after guest or agent loss.
pub fn barrier(marker: String) -> Result<i64, String> {
    use std::io::Write;
    if !marker.is_empty() {
        let mut out = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(marker)
            .map_err(|e| e.to_string())?;
        out.write_all(b"!").map_err(|e| e.to_string())?;
        out.sync_all().map_err(|e| e.to_string())?;
    }
    std::io::stderr()
        .write_all(b"!")
        .map_err(|e| e.to_string())?;
    // This is the blocked foreign operation, not test synchronization.
    // Bound the fixture if the controller or cleanup mechanism fails.
    let (_hold, blocked) = std::sync::mpsc::channel::<()>();
    let _ = blocked.recv_timeout(std::time::Duration::from_secs(15));
    Err("barrier was not terminated".to_owned())
}
pub fn pressure(n: i64) -> Result<i64, String> {
    use std::io::Write;
    if !(0..=2097152).contains(&n) {
        return Err("limit".to_owned());
    }
    std::io::stderr()
        .write_all(&vec![b'.'; n as usize])
        .map_err(|e| e.to_string())?;
    Ok(std::process::id().into())
}

pub fn nonfinite(_value: i64) -> f64 {
    f64::INFINITY
}
