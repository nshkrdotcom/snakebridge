pub fn square(x: i64) -> Result<i64, String> {
    x.checked_mul(x).ok_or_else(|| "overflow".to_owned())
}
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
pub fn size(bytes: Vec<u8>) -> i64 {
    bytes.len() as i64
}
pub fn barrier(port: i64) -> Result<i64, String> {
    use std::io::{Read, Write};
    let mut peer = std::net::TcpStream::connect((
        "127.0.0.1",
        u16::try_from(port).map_err(|e| e.to_string())?,
    ))
    .map_err(|e| e.to_string())?;
    peer.set_read_timeout(Some(std::time::Duration::from_secs(15)))
        .map_err(|e| e.to_string())?;
    peer.write_all(b"!").map_err(|e| e.to_string())?;
    let mut buf = [0u8];
    peer.read_exact(&mut buf).map_err(|e| e.to_string())?;
    if buf[0] == b'x' {
        std::process::exit(71)
    }
    Ok(std::process::id().into())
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
