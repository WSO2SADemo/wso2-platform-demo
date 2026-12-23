"""Serves the UI (this folder) and /config.js, which tells the page where the agent's API is.
Standard library only.   Usage: python3 serve.py <ui-port> <agent-port>"""

import http.server
import sys
from functools import partial
from pathlib import Path

UI_PORT, AGENT_PORT = int(sys.argv[1]), int(sys.argv[2])


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self) -> None:
        if self.path.split("?")[0] == "/config.js":
            body = f"window.AGENT_PORT = {AGENT_PORT};\n".encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/javascript")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        super().do_GET()

    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_message(self, *args) -> None:  # quiet: the agent's log is the interesting one
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", UI_PORT),
                                partial(Handler, directory=str(Path(__file__).parent))).serve_forever()
