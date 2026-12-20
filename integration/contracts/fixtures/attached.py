"""A real, independently started Python guest. Its lifetime ends at stdin EOF."""
from pathlib import Path
import sys
import json

sys.path[:0] = sys.argv[3:] + [str(Path(__file__).resolve().parent)]
from snakebridge_channel.server import create_server, read_token

server, service, endpoint = create_server(listen="127.0.0.1:0", worker_id="attached",
                                         token=read_token(sys.argv[1]), export_table=json.loads(Path(sys.argv[2]).read_text(encoding="utf-8")), insecure_loopback=True)
server.start()
service.start()
try:
    print(endpoint, flush=True)
    sys.stdin.buffer.read(1)
finally:
    service.stop()
    server.stop(0).wait(5)
