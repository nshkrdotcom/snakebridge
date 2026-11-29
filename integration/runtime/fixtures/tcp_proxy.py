"""A TCP failure fixture. Removing the control file drops established channels."""
import argparse
import json
from pathlib import Path
import select
import socket
import threading
import time


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--upstream", required=True)
    parser.add_argument("--control", required=True)
    options = parser.parse_args()
    host, port = options.upstream.rsplit(":", 1)
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    listener.settimeout(0.1)
    control = Path(options.control)
    control.touch(exist_ok=False)
    peers = set()
    lock = threading.Lock()
    running = threading.Event()
    running.set()

    def relay(client):
        upstream = socket.create_connection((host, int(port)), timeout=5)
        pair = (client, upstream)
        with lock:
            peers.update(pair)
        try:
            while running.is_set():
                readable, _, _ = select.select(pair, [], [], 0.1)
                for source in readable:
                    data = source.recv(65536)
                    if not data:
                        return
                    target = upstream if source is client else client
                    target.sendall(data)
        except OSError:
            pass
        finally:
            with lock:
                peers.difference_update(pair)
            for peer in pair:
                peer.close()

    print(json.dumps({"event": "ready", "endpoint": "127.0.0.1:" + str(listener.getsockname()[1])}), flush=True)
    try:
        while control.exists():
            try:
                client, _ = listener.accept()
            except socket.timeout:
                continue
            threading.Thread(target=relay, args=(client,), daemon=True).start()
    finally:
        running.clear()
        listener.close()
        with lock:
            for peer in list(peers):
                try:
                    peer.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                peer.close()
        # Remain alive to distinguish a dead connection from worker termination.
        while True:
            time.sleep(1)


if __name__ == "__main__":
    main()
