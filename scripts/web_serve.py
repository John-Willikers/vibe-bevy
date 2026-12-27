"""Serves a Bevy web build: `python3 web_serve.py <port> <folder>`.

Used by `bevy.sh web` in the bevy-web module's container. Listens on all
addresses (the container's port is published on the server's loopback by
Vibe IDE), serves .wasm as application/wasm, and tells the browser not to
cache anything, so a reload after a rebuild always gets the new game.
"""

import functools
import http.server
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        ".wasm": "application/wasm",
        ".js": "text/javascript",
    }

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_message(self, format, *args):
        # Only errors: every asset request would flood the Run view.
        if len(args) > 1 and str(args[1]).startswith(("4", "5")):
            super().log_message(format, *args)


def main():
    port, folder = int(sys.argv[1]), sys.argv[2]
    handler = functools.partial(Handler, directory=folder)
    with http.server.ThreadingHTTPServer(("0.0.0.0", port), handler) as server:
        print(f"Serving {folder} on port {port}", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
