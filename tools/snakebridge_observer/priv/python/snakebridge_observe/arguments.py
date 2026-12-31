"""Closed CLI parsing preserves intentionally repeated selections only."""
import argparse
import sys


class Arguments(argparse.ArgumentParser):
    def __init__(self, *args, repeatable=(), **kwargs):
        super().__init__(*args, allow_abbrev=False, **kwargs)
        self.repeatable = frozenset(repeatable)

    def parse_args(self, args=None, namespace=None):
        words = list(sys.argv[1:] if args is None else args)
        seen = set()
        for word in words:
            if word == "--":
                break
            if word.startswith("--"):
                name = word.partition("=")[0]
                if name in seen and name not in self.repeatable:
                    self.error("duplicate singleton option " + name)
                seen.add(name)
        return super().parse_args(words, namespace)
