#!/usr/bin/env python3
"""Zero-dependency local HTTP server for Coco Animation & Hat Studio.

Serves the static web studio from tools/animation-studio/, exposes Assets/Sprites/
at /sprites/<name>.png, and persists hat anchors + animation review notes in
tools/animation-studio/data/.

Usage:
    python3 tools/animation-studio/serve.py [--port 8765] [--open]
"""

from __future__ import annotations

import argparse
import json
import mimetypes
import os
import re
import subprocess
import sys
import urllib.parse
import webbrowser
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

STUDIO_DIR = Path(__file__).resolve().parent
REPO_ROOT = STUDIO_DIR.parent.parent
SPRITES_DIR = REPO_ROOT / "Assets" / "Sprites"
DATA_DIR = STUDIO_DIR / "data"

SAFE_PNG_RE = re.compile(r"^[a-z0-9_]+\.png$")

DATA_FILES = {
    "/api/hat-anchors": DATA_DIR / "hat-anchors.json",
    "/api/review": DATA_DIR / "review.json",
}


class StudioHandler(BaseHTTPRequestHandler):
    server_version = "CocoAnimationStudio/1.0"

    def log_message(self, format: str, *args) -> None:
        # Keep terminal output tidy: log API writes and errors only.
        if args and str(args[0]).startswith("POST"):
            super().log_message(format, *args)

    def _send_bytes(
        self,
        body: bytes,
        content_type: str,
        status: int = HTTPStatus.OK,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_json(self, payload: object, status: int = HTTPStatus.OK) -> None:
        raw = json.dumps(payload, indent=2, ensure_ascii=False).encode("utf-8")
        self._send_bytes(raw, "application/json; charset=utf-8", status)

    def do_GET(self) -> None:
        if not self._is_host_ours():
            self._send_json({"error": "Not from the Studio"}, HTTPStatus.FORBIDDEN)
            return

        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        if path == "/api/health":
            self._send_json({"ok": True, "spritesDir": str(SPRITES_DIR)})
            return

        if path == "/api/sprites":
            self._handle_list_sprites()
            return

        if path in DATA_FILES:
            target = DATA_FILES[path]
            if target.exists():
                try:
                    data = json.loads(target.read_text(encoding="utf-8"))
                    self._send_json({"exists": True, "data": data})
                except (OSError, json.JSONDecodeError) as exc:
                    self._send_json(
                        {"exists": False, "error": str(exc)},
                        status=HTTPStatus.INTERNAL_SERVER_ERROR,
                    )
            else:
                self._send_json({"exists": False, "data": None})
            return

        if path.startswith("/sprites/"):
            filename = path[len("/sprites/") :]
            if not SAFE_PNG_RE.match(filename):
                self._send_json({"error": "Invalid sprite name"}, HTTPStatus.BAD_REQUEST)
                return
            sprite_path = SPRITES_DIR / filename
            if not sprite_path.is_file():
                self._send_json({"error": "Sprite not found"}, HTTPStatus.NOT_FOUND)
                return
            self._send_bytes(sprite_path.read_bytes(), "image/png")
            return

        # Static files from STUDIO_DIR
        rel = "index.html" if path in ("/", "") else path.lstrip("/")
        candidate = (STUDIO_DIR / rel).resolve()
        if not candidate.is_relative_to(STUDIO_DIR) or not candidate.is_file():
            self._send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)
            return

        ctype, _ = mimetypes.guess_type(str(candidate))
        if ctype is None:
            ctype = "application/octet-stream"
        elif ctype.startswith("text/") or ctype in ("application/javascript", "application/json"):
            ctype = f"{ctype}; charset=utf-8"
        self._send_bytes(candidate.read_bytes(), ctype)

    def _is_host_ours(self) -> bool:
        """A site can point its own name at 127.0.0.1 and read the answers: only our names count."""
        host = self.headers.get("Host", "")
        bound, port = self.server.server_address[:2]
        return not bound.startswith("127.") or host in (f"{bound}:{port}", f"localhost:{port}")

    def _is_from_studio(self) -> bool:
        """Any page open in the browser can reach this server: only the Studio's own may write."""
        origin = self.headers.get("Origin")
        return self._is_host_ours() and (
            origin is None or origin == f"http://{self.headers.get('Host', '')}")

    def do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path

        if path not in DATA_FILES:
            self._send_json({"error": "Unknown endpoint"}, HTTPStatus.NOT_FOUND)
            return

        if not self._is_from_studio():
            self._send_json({"error": "Not from the Studio"}, HTTPStatus.FORBIDDEN)
            return
        if self.headers.get_content_type() != "application/json":
            self._send_json({"error": "Expected application/json"}, HTTPStatus.UNSUPPORTED_MEDIA_TYPE)
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json({"error": "Invalid Content-Length"}, HTTPStatus.BAD_REQUEST)
            return

        if length <= 0 or length > 5 * 1024 * 1024:
            self._send_json({"error": "Payload size out of bounds"}, HTTPStatus.BAD_REQUEST)
            return

        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            self._send_json({"error": f"Invalid JSON: {exc}"}, HTTPStatus.BAD_REQUEST)
            return

        target = DATA_FILES[path]
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        tmp = target.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        os.replace(tmp, target)
        try:
            display_path = str(target.relative_to(REPO_ROOT))
        except ValueError:
            display_path = str(target)
        self._send_json({"ok": True, "path": display_path})

    def _handle_list_sprites(self) -> None:
        if not SPRITES_DIR.is_dir():
            self._send_json(
                {"error": f"Sprites directory not found: {SPRITES_DIR}"},
                HTTPStatus.INTERNAL_SERVER_ERROR,
            )
            return

        plain = []
        hat = []
        for entry in sorted(SPRITES_DIR.iterdir()):
            if not entry.is_file() or entry.suffix != ".png":
                continue
            stem = entry.stem
            if stem.endswith("_hat"):
                hat.append(stem[: -len("_hat")])
            else:
                plain.append(stem)

        self._send_json({"plain": plain, "hat": hat})


def main() -> int:
    parser = argparse.ArgumentParser(description="Run Coco Animation & Hat Studio.")
    parser.add_argument("--host", default="127.0.0.1", help="Bind host (default: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8765, help="Bind port (default: 8765)")
    parser.add_argument("--open", action="store_true", help="Open the studio in the default browser")
    args = parser.parse_args()

    if not SPRITES_DIR.is_dir():
        print(f"ERROR: Assets/Sprites not found at {SPRITES_DIR}", file=sys.stderr)
        return 1

    server = ThreadingHTTPServer((args.host, args.port), StudioHandler)
    server.allow_reuse_address = True
    url = f"http://{args.host}:{args.port}/"
    print(f"Coco Animation & Hat Studio running at {url}")
    print(f"Serving sprites from {SPRITES_DIR}")
    print("Press Ctrl+C to stop.")

    if args.open:
        if sys.platform == "darwin":
            subprocess.Popen(["open", url])
        else:
            webbrowser.open(url)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
