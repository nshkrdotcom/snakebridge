"""Test-only external process manager. stdin 'stop' ends its own child group.

This is a fixture owner, not Snakepit's production lifecycle provider. Tests do
not infer durable workload reclamation or arbitrary descendant containment from
this manager. The child leader remains unreaped until group cleanup is signalled.
"""
import os
import selectors
import signal
import subprocess
import sys


def main():
    child = subprocess.Popen(sys.argv[1:], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, start_new_session=True)
    selector = selectors.DefaultSelector()
    selector.register(sys.stdin.buffer, selectors.EVENT_READ, "control")
    selector.register(child.stdout, selectors.EVENT_READ, "output")
    try:
        while True:
            for key, _event in selector.select(0.1):
                data = os.read(key.fileobj.fileno(), 8192)
                if key.data == "control":
                    if not data or b"stop" in data:
                        return
                elif data:
                    sys.stdout.buffer.write(data)
                    sys.stdout.buffer.flush()
                else:
                    return
    finally:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        child.wait()
        selector.close()
        child.stdout.close()


if __name__ == "__main__":
    main()
