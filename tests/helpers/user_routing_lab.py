import json
import socket
import subprocess
import sys
import threading
import time
from contextlib import ExitStack, closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class TestOutbound(BaseHTTPRequestHandler):
    def do_CONNECT(self):
        self.connection.settimeout(4)
        self.send_response(200)
        self.end_headers()
        while True:
            line = self.rfile.readline()
            if not line:
                return
            if line == b"\r\n":
                break
        body = self.server.label.encode()
        self.wfile.write(
            b"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: "
            + str(len(body)).encode()
            + b"\r\n\r\n"
            + body
        )

    def log_message(self, *args):
        pass


def check_routes(binary, config_path, work):
    config = json.loads(Path(config_path).read_text())
    with ExitStack() as stack:
        for outbound in config["outbounds"]:
            if outbound["type"] != "http":
                continue
            server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), TestOutbound))
            server.label = outbound["tag"]
            threading.Thread(target=server.serve_forever, daemon=True).start()
            stack.callback(server.shutdown)
            outbound["server_port"] = server.server_port

        ports = {}
        with ExitStack() as reservations:
            for inbound in config["inbounds"]:
                sock = reservations.enter_context(closing(socket.socket()))
                sock.bind(("127.0.0.1", 0))
                ports[inbound["tag"]] = inbound["listen_port"] = sock.getsockname()[1]
        runtime_path = Path(work) / "runtime.json"
        runtime_path.write_text(json.dumps(config))
        log_path = Path(work) / "runtime.log"
        with log_path.open("w") as log:
            service = stack.enter_context(
                subprocess.Popen([binary, "run", "-c", str(runtime_path)], stdout=log, stderr=log)
            )
            stack.callback(service.terminate)
            for _ in range(80):
                if service.poll() is not None:
                    break
                try:
                    with socket.create_connection(("127.0.0.1", ports["a"]), timeout=0.1):
                        break
                except OSError:
                    time.sleep(0.05)
            else:
                raise AssertionError("sing-box did not start")
            if service.poll() is not None:
                raise AssertionError(log_path.read_text())

            for inbound, user, domain, expected in [
                ("a", "alice", "private.example.com", "one"),
                ("a", "alice", "child.private.example.com", "two"),
                ("a", "alice", "public.example.com", "two"),
                ("a", "alice", "unmatched.example.net", "one"),
                ("a", "bob", "private.example.com", "two"),
                ("b", "alice", "private.example.com", "two"),
                ("a", "alice", "deny.example", None),
            ]:
                result = subprocess.run(
                    ["curl", "-fsS", "--max-time", "5", "--noproxy", "",
                     "--proxy", f"socks5h://127.0.0.1:{ports[inbound]}",
                     "--proxy-user", f"{user}:secret", f"http://{domain}/"],
                    capture_output=True, text=True, timeout=7,
                )
                if expected is None:
                    assert result.returncode, (inbound, user, domain, result.stdout)
                else:
                    assert result.returncode == 0 and result.stdout == expected, (
                        inbound, user, domain, expected, result.stdout, result.stderr, log_path.read_text()
                    )


if __name__ == "__main__":
    check_routes(*sys.argv[1:])
