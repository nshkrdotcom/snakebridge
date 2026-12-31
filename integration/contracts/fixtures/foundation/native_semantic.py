"""Independent direct Python oracle: no Bridge/Pit converter, table or import.

Calls real copy.copy, builtins.len/sorted and math.sqrt. The symbolic ownership
ledger is fixture state; no live guest token enters this process.
"""
import argparse
import copy
import json
import math
from pathlib import Path
import sys


def run(actions):
    if not 1 <= len(actions) <= 20 or actions[0]["kind"] != "retain":
        raise ValueError("history bounds")
    objects, aliases, output = {}, [], []
    serial = 0
    for action in actions:
        kind = action["kind"]
        value, error, status = None, None, "completed"
        if kind == "retain":
            raw = bytes.fromhex(action["bytes_hex"])
            if len(raw) > 64:
                raise ValueError("native fixture input bounds")
            objects[serial] = copy.copy(raw)
            aliases.append(serial)
            serial += 1
            value = {"handle_kind": "buffer"}
        elif kind == "sort":
            value = sorted(action["values"])
        elif kind == "error":
            try:
                math.sqrt(-1)
            except ValueError as failure:
                error = {"code": "foreign_error", "message": str(failure)}
            else:
                raise AssertionError("native error disappeared")
        else:
            identifier = aliases[action["index"] % len(aliases)]
            if kind == "alias":
                aliases.append(identifier)
                value = {"alias": identifier}
            elif kind == "stale" or identifier not in objects:
                status, error = "rejected", {"code": "stale_handle"}
            elif kind == "size":
                value = len(objects[identifier])
            elif kind == "release":
                del objects[identifier]
            else:
                raise ValueError("unknown history action")
        output.append(dict(status=status, value=value, error=error))
    count = len(objects)
    objects.clear()
    return dict(schema="snakebridge.semantic.observation/1", language="python",
                observations=output, live_before_close=count,
                live_after_close=len(objects), cleanup="complete")


def main():
    if sys.version_info < (3, 13):
        raise RuntimeError("Python3.13 or later required")
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", required=True)
    words = sys.argv[1:]
    words = words[:words.index("--")] if "--" in words else words
    singletons = [word.partition("=")[0] for word in words if word.startswith("--")]
    if len(singletons) != len(set(singletons)):
        parser.error("duplicate singleton option")
    args = parser.parse_args()
    source = Path(args.input)
    if source.stat().st_size > 262144:
        raise ValueError("history file bound")
    document = json.loads(source.read_bytes())
    if set(document) != {"schema", "actions"} or document["schema"] != "snakebridge.semantic.history/1":
        raise ValueError("history schema")
    result = run(document["actions"])
    with Path(args.output).open("x", encoding="utf-8") as stream:
        json.dump(result, stream, sort_keys=True, separators=(",", ":"))


if __name__ == "__main__":
    main()
