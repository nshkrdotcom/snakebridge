use pulldown_cmark::{html, Parser};

pub fn render(markdown: String) -> String {
    let mut output = String::new();
    html::push_html(&mut output, Parser::new(&markdown));
    output
}

use flate2::{read::MultiGzDecoder, write::GzEncoder, Compression};
use image::{imageops::FilterType, ImageFormat};
use std::io::{Read, Write};

const LIMIT: usize = 256 * 1024;

fn bounded(data: Vec<u8>) -> Result<Vec<u8>, String> {
    if data.len() > LIMIT {
        return Err("payload exceeds 256 KiB".into());
    }
    Ok(data)
}

pub fn compact_json(data: Vec<u8>) -> Result<Vec<u8>, String> {
    let value: serde_json::Value =
        serde_json::from_slice(&bounded(data)?).map_err(|e| e.to_string())?;
    bounded(serde_json::to_vec(&value).map_err(|e| e.to_string())?)
}

pub fn compress(data: Vec<u8>) -> Result<Vec<u8>, String> {
    let mut writer = GzEncoder::new(Vec::new(), Compression::fast());
    writer
        .write_all(&bounded(data)?)
        .map_err(|e| e.to_string())?;
    writer.finish().map_err(|e| e.to_string())
}

pub fn decompress(data: Vec<u8>) -> Result<Vec<u8>, String> {
    let mut output = Vec::new();
    MultiGzDecoder::new(data.as_slice())
        .take((LIMIT + 1) as u64)
        .read_to_end(&mut output)
        .map_err(|e| e.to_string())?;
    bounded(output)
}

// Restrict the decoder to one uncompressed, bottom-up RGB24 BMP layout.
pub fn thumbnail(data: Vec<u8>) -> Result<Vec<u8>, String> {
    if data.len() < 54
        || &data[..2] != b"BM"
        || data[10..18] != [54, 0, 0, 0, 40, 0, 0, 0]
        || data[26..34] != [1, 0, 24, 0, 0, 0, 0, 0]
        || data[46..54] != [0; 8]
    {
        return Err("expected RGB24 BMP".into());
    }
    let width = u32::from_le_bytes(data[18..22].try_into().unwrap());
    let height = u32::from_le_bytes(data[22..26].try_into().unwrap());
    if !(1..=512).contains(&width)
        || !(1..=512).contains(&height)
        || data.len() != (54 + (3 * width).next_multiple_of(4) * height) as usize
    {
        return Err("invalid BMP dimensions".into());
    }
    let image =
        image::load_from_memory_with_format(&data, ImageFormat::Bmp).map_err(|e| e.to_string())?;
    Ok(image
        .resize_exact(32, 32, FilterType::Nearest)
        .into_rgb8()
        .into_raw())
}
