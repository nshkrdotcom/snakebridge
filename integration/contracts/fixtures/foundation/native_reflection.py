"""Independent direct native ABI2 semantic oracle, with no SDK/converter import."""
import argparse
import importlib.util
import json
import math
from pathlib import Path
import sys


def normalized(value):
    if value is None or type(value) in (str, bool):
        return value
    if type(value) is int:
        return {"integer": str(value)}
    if type(value) is bytes:
        return {"bytes_hex": value.hex()}
    if type(value) is float and not math.isfinite(value):
        return {"extension": "float", "value": "nan" if math.isnan(value) else "infinity" if value > 0 else "negative_infinity"}
    if type(value) is list:
        return list(map(normalized, value))
    if type(value) is dict:
        return {"extension": "dict", "value": [[normalized(k), normalized(v)] for k, v in value.items()]}
    if type(value) in (tuple, set, frozenset):
        items = list(map(normalized, value))
        if type(value) in (set, frozenset):
            items.sort(key=lambda item: json.dumps(item, sort_keys=True, separators=(",", ":")))
        return {"extension": type(value).__name__, "value": items}
    raise ValueError("outside the independently selected semantic envelope")


def rich(name):
    return {"bigint": 10 ** 90 + 7, "bytes": b"\x00\xff", "tuple": (3, None),
            "dict": {"z": 1, 7: "integer-key"}, "set": {2, 1}, "frozenset": frozenset((2, 1)),
            "nan": float("nan")}[name]


def completed(value=None):
    return {"status": "completed", "error": None, "value": value}


def rejected(code="stale_handle"):
    return {"status": "rejected", "error": code, "value": None}


def run(foreign, actions):
    if not 2 <= len(actions) <= 20 or [a["kind"] for a in actions[:2]] != ["box", "cursor"]:
        raise ValueError("bounded history requires both real resource kinds")
    live, boxes, cursors, serial, observations = {}, [], [], 0, []
    for action in actions:
        kind = action["kind"]
        if kind in ("box", "cursor"):
            value = foreign.Box(action["values"]) if kind == "box" else foreign.Cursor(action["values"])
            live[serial] = value
            (boxes if kind == "box" else cursors).append(serial)
            serial += 1
            observations.append(completed({"handle_kind": "object" if kind == "box" else "iterator"}))
        elif kind == "kwargs":
            args = [] if action["omit"] else [action["value"]]
            value = foreign.echo(*args, **dict(action["pairs"]))
            observations.append(completed(normalized(value)))
        elif kind == "rich":
            observations.append(completed(normalized(foreign.identity(rich(action["name"])))))
        elif kind == "error":
            try:
                foreign.fail()
            except ValueError:
                observations.append({"status": "completed", "error": "python_exception", "value": None})
            else:
                raise AssertionError("native exception disappeared")
        else:
            table = cursors if kind in ("next", "close_cursor") else boxes
            identity = table[action["index"] % len(table)]
            if kind == "alias":
                boxes.append(identity)
                observations.append(completed({"alias": identity}))
            elif identity not in live or kind == "stale":
                observations.append(rejected())
            elif kind == "append":
                observations.append(completed(normalized(live[identity].append(action["value"]))))
            elif kind == "attr":
                observations.append(completed(normalized(live[identity].values)))
            elif kind == "release":
                del live[identity]
                observations.append(completed())
            elif kind == "close_cursor":
                live.pop(identity).close()
                observations.append(completed())
            elif kind == "next":
                try:
                    item = next(live[identity])
                except StopIteration:
                    live.pop(identity).close()
                    observations.append(completed({"state": "done", "value": None}))
                else:
                    observations.append(completed({"state": "item", "value": normalized(item)}))
            else:
                raise ValueError("unknown semantic action")
    count, before = len(live), foreign.stats()
    for value in live.values():
        if isinstance(value, foreign.Cursor):
            value.close()
    live.clear()
    return {"schema": "snakebridge.reflection.observation/1", "observations": observations,
            "live_before_close": count, "live_after_close": len(live),
            "native_stats_before": before, "native_stats_after": foreign.stats(), "cleanup": "complete"}


def main():
    if sys.version_info < (3, 13):
        raise RuntimeError("Python3.13 required")
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--library", required=True)
    words = sys.argv[1:]
    words = words[:words.index("--")] if "--" in words else words
    singletons = [word.partition("=")[0] for word in words if word.startswith("--")]
    if len(singletons) != len(set(singletons)):
        parser.error("duplicate singleton option")
    options = parser.parse_args()
    source = Path(options.input)
    if source.stat().st_size > 262144:
        raise ValueError("bounded native history")
    document = json.loads(source.read_bytes())
    if set(document) != {"schema", "actions"} or document["schema"] != "snakebridge.reflection.history/1":
        raise ValueError("history schema")
    spec = importlib.util.spec_from_file_location("independent_reflection_native", options.library)
    foreign = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(foreign)
    result = run(foreign, document["actions"])
    with Path(options.output).open("x", encoding="utf8") as stream:
        json.dump(result, stream, sort_keys=True, separators=(",", ":"))


if __name__ == "__main__":
    main()
