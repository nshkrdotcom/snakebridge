"""Static PNG and BMP projections. Foreign objects never escape the call."""
import io
import struct
import zlib

LIMIT = 1 << 20


class Sink(io.BytesIO):
    def write(self, data):
        if self.tell() + len(data) > LIMIT:
            raise ValueError("encoded image limit")
        return super().write(data)


def header(data):
    if len(data) > LIMIT:
        raise ValueError("input limit")
    if data.startswith(b"BM"):
        size, offset, dib, w, h, planes, bits, codec = struct.unpack_from("<I4xIIIiHHI", data, 2)
        if ((size, offset, dib, planes, bits, codec) != (len(data), 54, 40, 1, 24, 0)
                or 54 + ((w * 3 + 3) // 4) * 4 * h != size):
            raise ValueError("invalid BMP layout")
        return "BMP", w, h, "RGB"
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("unsupported format")
    # Limit the accepted stream to a single raster with no ancillary chunks.
    pos, pixels = 8, False
    view = memoryview(data)
    while pos + 12 <= len(data):
        length, kind = struct.unpack_from(">I4s", data, pos)
        end = pos + 8 + length
        if end + 4 > len(data) or zlib.crc32(view[pos + 4:end]) != int.from_bytes(view[end:end + 4], "big"):
            raise ValueError("invalid PNG chunk")
        if pos == 8:
            if kind != b"IHDR" or length != 13:
                raise ValueError("invalid PNG header")
            w, h, depth, color, compression, filtering, interlace = struct.unpack_from(">IIBBBBB", data, 16)
            if depth != 8 or color not in (2, 6) or compression or filtering or interlace:
                raise ValueError("unsupported PNG mode")
        elif kind == b"IDAT":
            pixels = True
        elif kind == b"IEND" and length == 0 and end + 4 == len(data) and pixels:
            return "PNG", w, h, "RGBA" if color == 6 else "RGB"
        else:
            raise ValueError("unsupported PNG chunk")
        pos = end + 4
    raise ValueError("incomplete PNG")


def process(open_image, data, rect):
    fmt, w, h, mode = header(data)
    if not (1 <= w <= 4096 and 1 <= h <= 4096 and w * h <= 4194304):
        raise ValueError("image dimensions")
    if rect is not None:
        x, y, width, height = (rect[key] for key in ("x", "y", "width", "height"))
        if not (0 <= x < x + width <= w and 0 <= y < y + height <= h):
            raise ValueError("invalid crop")
    with open_image(io.BytesIO(data), formats=[fmt]) as source:
        if source.size != (w, h) or source.mode != mode:
            raise ValueError("inconsistent raster")
        source.load()
        if rect is None:
            return {"width": w, "height": h, "mode": mode}
        with source.crop((x, y, x + width, y + height)) as crop, Sink() as out:
            crop.info.clear()
            crop.save(out, format="PNG")
            return out.getvalue()
