"""Small stateful foreign library used by independent native and ABI2 callers."""
_created_boxes = 0
_created_cursors = 0
_closed_cursors = 0
_broken_close_attempts = 0


class Box:
    def __init__(self, values):
        global _created_boxes
        _created_boxes += 1
        self.values = list(values)

    def append(self, value):
        self.values.append(value)


class Cursor:
    def __init__(self, values):
        global _created_cursors
        _created_cursors += 1
        self.values, self.position, self.closed = list(values), 0, False

    def __iter__(self):
        return self

    def __next__(self):
        if self.closed or self.position == len(self.values):
            raise StopIteration
        value = self.values[self.position]
        self.position += 1
        return value

    def close(self):
        global _closed_cursors
        if self.closed:
            raise RuntimeError("foreign cursor finalized twice")
        self.closed = True
        _closed_cursors += 1
        return False  # Normal completion has the declared close meaning.


class BrokenCursor(Cursor):
    def close(self):
        global _broken_close_attempts
        _broken_close_attempts += 1
        raise RuntimeError("foreign finalizer has not completed")


def broken_stats():
    return _broken_close_attempts


def echo(value="omitted", **kwargs):
    return [value, list(kwargs.items())]


def identity(value):
    return value


def fail():
    raise ValueError("native fixture failure")


def stats():
    return [_created_boxes, _created_cursors, _closed_cursors]
