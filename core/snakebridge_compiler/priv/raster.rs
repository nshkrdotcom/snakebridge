// Compiled only for a selected raster projection.
mod raster {
    use super::CopyValue;
    use snakepit_guest::{HandlerError, HandlerResult};
    use std::io::Cursor;
    use __CRATE__::{ColorType, ImageFormat, ImageReader, Limits};

    fn invalid(reason: &str) -> HandlerError {
        HandlerError::Foreign(reason.to_owned())
    }

    fn header(data: &[u8]) -> HandlerResult<(ImageFormat, u32, u32, ColorType)> {
        if data.len() > 1_048_576 {
            return Err(invalid("input limit"));
        }
        if data.starts_with(b"BM") && data.len() >= 54 {
            let word = |i: usize| u32::from_le_bytes(data[i..i + 4].try_into().unwrap());
            let (w, h) = (word(18), word(22));
            if word(2) as usize != data.len()
                || word(10) != 54
                || word(14) != 40
                || word(26) != 0x0018_0001
                || word(30) != 0
                || w > 4096
                || h > 4096
                || 54 + (w * 3).div_ceil(4) * 4 * h != word(2)
            {
                return Err(invalid("invalid BMP layout"));
            }
            return Ok((ImageFormat::Bmp, w, h, ColorType::Rgb8));
        }
        if !data.starts_with(b"\x89PNG\r\n\x1a\n") || data.len() < 33 {
            return Err(invalid("unsupported format"));
        }
        let word = |i: usize| u32::from_be_bytes(data[i..i + 4].try_into().unwrap());
        let (w, h) = (word(16), word(20));
        let mode = match data[24..29] {
            [8, 2, 0, 0, 0] => ColorType::Rgb8,
            [8, 6, 0, 0, 0] => ColorType::Rgba8,
            _ => return Err(invalid("unsupported PNG mode")),
        };
        let mut pos = 8;
        let mut pixels = false;
        while pos + 12 <= data.len() {
            let length = word(pos) as usize;
            if length > data.len() - pos - 12 {
                return Err(invalid("truncated PNG"));
            }
            let end = pos + 8 + length;
            if crc32fast::hash(&data[pos + 4..end]) != word(end) {
                return Err(invalid("PNG checksum"));
            }
            match &data[pos + 4..pos + 8] {
                b"IHDR" if pos == 8 && length == 13 => {}
                b"IDAT" if pos > 8 => pixels = true,
                b"IEND" if length == 0 && pixels && end + 4 == data.len() => {
                    return Ok((ImageFormat::Png, w, h, mode))
                }
                _ => return Err(invalid("unsupported PNG chunk")),
            }
            pos = end + 4;
        }
        Err(invalid("incomplete PNG"))
    }

    pub fn process(
        data: &[u8],
        rect: Option<[i64; 4]>,
    ) -> HandlerResult<(serde_json::Value, Vec<u8>)> {
        let (fmt, w, h, mode) = header(data)?;
        if !(1..=4096).contains(&w) || !(1..=4096).contains(&h) || w * h > 4_194_304 {
            return Err(invalid("image dimensions"));
        }
        if let Some([x, y, width, height]) = rect {
            if x < 0
                || y < 0
                || width <= 0
                || height <= 0
                || width > i64::from(w) - x
                || height > i64::from(h) - y
            {
                return Err(invalid("invalid crop"));
            }
        }
        let mut reader = ImageReader::with_format(Cursor::new(data), fmt);
        let mut limits = Limits::default();
        limits.max_image_width = Some(w);
        limits.max_image_height = Some(h);
        limits.max_alloc = Some(16_777_216);
        reader.limits(limits);
        let image = reader.decode().map_err(|e| invalid(&e.to_string()))?;
        if image.width() != w || image.height() != h || image.color() != mode {
            return Err(invalid("inconsistent raster"));
        }
        if let Some([x, y, width, height]) = rect {
            let crop = image.crop_imm(x as u32, y as u32, width as u32, height as u32);
            drop(image);
            let mut out = vec![0u8; 1_048_576];
            let mut sink = Cursor::new(out.as_mut_slice());
            crop.write_to(&mut sink, ImageFormat::Png)
                .map_err(|e| invalid(&e.to_string()))?;
            let written = sink.position() as usize;
            out.truncate(written);
            out.write()
        } else {
            let name = if mode == ColorType::Rgb8 {
                "RGB"
            } else {
                "RGBA"
            };
            serde_json::json!({"width":w,"height":h,"mode":name}).write()
        }
    }
}
