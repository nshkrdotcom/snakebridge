"""Bounded byte operations selected by the example application."""
import gzip
from io import BytesIO
from struct import unpack_from

import orjson
from PIL import Image

LIMIT = 256 * 1024


def bounded(data):
    if len(data) > LIMIT:
        raise ValueError("payload exceeds 256 KiB")
    return data


def compact_json(data):
    return bounded(orjson.dumps(orjson.loads(bounded(data)), option=orjson.OPT_SORT_KEYS))


class Archive:
    level = 1

    @classmethod
    def compress(cls, data):
        return gzip.compress(bounded(data), compresslevel=cls.level, mtime=0)

    @staticmethod
    def decompress(data):
        if not data.startswith(b"\x1f\x8b"):
            raise ValueError("expected gzip data")
        with gzip.GzipFile(fileobj=BytesIO(data), mode="rb") as stream:
            return bounded(stream.read(LIMIT + 1))


def thumbnail(data):
    """Resize a bottom-up RGB24 BMP to 32 by 32 packed RGB pixels."""
    if len(data) < 54 or data[:2] != b"BM":
        raise ValueError("expected BMP")
    offset, header, width, height, planes, depth, codec = unpack_from("<IIIIHHI", data, 10)
    if (offset, header, planes, depth, codec) != (54, 40, 1, 24, 0) or any(data[46:54]):
        raise ValueError("expected RGB24 BMP")
    if not (1 <= width <= 512 and 1 <= height <= 512) or len(data) != 54 + ((3 * width + 3) & ~3) * height:
        raise ValueError("invalid BMP dimensions")
    with Image.open(BytesIO(data), formats=["BMP"]) as image:
        return image.resize((32, 32), Image.Resampling.NEAREST).tobytes()
