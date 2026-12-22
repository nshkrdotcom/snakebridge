// Concrete ownership for the generic hex API. Only the consumer depends on hex.
pub struct Summary {
    pub bytes: Vec<u8>,
    pub offsets: Vec<i64>,
    pub first_zero: Option<i64>,
}

pub fn decode(text: String) -> Result<Summary, String> {
    let bytes = hex::decode(text).map_err(|_| "invalid_hex".to_owned())?;
    let offsets = (0..bytes.len() as i64).collect();
    let first_zero = bytes.iter().position(|n| *n == 0).map(|i| i as i64);
    Ok(Summary {
        bytes,
        offsets,
        first_zero,
    })
}

pub fn encode(bytes: Vec<u8>) -> String {
    hex::encode(bytes)
}
