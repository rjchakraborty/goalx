#!/usr/bin/env python3
"""Local/staging static HTTP pack & model server for GoalX On-Device Sara.

Serves:
  - GET/HEAD /manifest.json
  - GET/HEAD /packs/<filename>.pack.gz
  - GET/HEAD /models/<filename>.zip

Supports ETag, 304 Not Modified, Content-Length, Accept-Ranges, HTTP 206 Range
requests, and 64 KB buffered streaming using only the Python standard library.
"""

from __future__ import annotations

import argparse
import hashlib
import http.server
import json
import os
from pathlib import Path
import re
import socketserver
import sys
import tempfile
from urllib.parse import urlparse


CHUNK_SIZE = 64 * 1024

_ALLOWED_CONTENT_TYPES = {
    ".json": "application/json; charset=utf-8",
    ".gz": "application/gzip",
    ".zip": "application/zip",
}

_RANGE_RE = re.compile(r"^bytes=(\d*)-(\d*)$")


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(CHUNK_SIZE)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest().lower()


def _parse_if_none_match(header_value: str | None) -> set[str]:
    if not header_value:
        return set()
    tags = set()
    for part in header_value.split(","):
        cleaned = part.strip()
        if cleaned.startswith("W/"):
            cleaned = cleaned[2:].strip()
        if cleaned:
            tags.add(cleaned)
    return tags


def _parse_range_header(header_value: str, total_size: int) -> tuple[int, int] | None:
    if total_size <= 0:
        return None
    m = _RANGE_RE.match(header_value.strip())
    if not m:
        return None
    start_s, end_s = m.group(1), m.group(2)
    if not start_s and not end_s:
        return None
    if not start_s:
        suffix = int(end_s)
        if suffix <= 0:
            return None
        start = max(0, total_size - suffix)
        end = total_size - 1
        return (start, end)
    start = int(start_s)
    end = total_size - 1 if not end_s else min(int(end_s), total_size - 1)
    if start < 0 or start >= total_size or end < start:
        return None
    return (start, end)


class SaraPackServerConfig:
    def __init__(
        self,
        dist_dir: Path,
        base_url: str | None = None,
        quiet: bool = False,
    ) -> None:
        self.dist_dir = dist_dir.resolve()
        self.base_url = base_url.rstrip("/") if base_url else None
        self.quiet = quiet

    def resolve_request_file(self, url_path: str) -> Path | None:
        cleaned = url_path.lstrip("/")
        if not cleaned or ".." in cleaned.split("/"):
            return None
        parts = cleaned.split("/")
        if cleaned == "manifest.json":
            candidate = self.dist_dir / "manifest.json"
        elif len(parts) == 2 and parts[0] in ("packs", "models") and parts[1]:
            candidate = self.dist_dir / parts[0] / parts[1]
        else:
            return None
        try:
            resolved = candidate.resolve()
            resolved.relative_to(self.dist_dir)
        except ValueError:
            return None
        if not resolved.is_file():
            return None
        return resolved


class _SaraPackHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "GoalXSaraPackServer/1.0"

    @property
    def cfg(self) -> SaraPackServerConfig:
        return self.server.pack_config  # type: ignore[attr-defined]

    def log_message(self, format: str, *args: object) -> None:
        if not self.cfg.quiet:
            super().log_message(format, *args)

    def do_HEAD(self) -> None:
        self._serve(send_body=False)

    def do_GET(self) -> None:
        self._serve(send_body=True)

    def _serve(self, *, send_body: bool) -> None:
        parsed = urlparse(self.path)
        file_path = self.cfg.resolve_request_file(parsed.path)
        if file_path is None:
            self._send_error_json(404, "Not found")
            return

        if parsed.path == "/manifest.json" and self.cfg.base_url:
            raw_manifest = json.loads(file_path.read_text(encoding="utf-8"))
            if "packUrl" in raw_manifest and raw_manifest["packUrl"]:
                pack_name = Path(urlparse(raw_manifest["packUrl"]).path).name
                if pack_name:
                    raw_manifest["packUrl"] = f"{self.cfg.base_url}/packs/{pack_name}"
            if "modelUrl" in raw_manifest and raw_manifest["modelUrl"]:
                model_name = Path(urlparse(raw_manifest["modelUrl"]).path).name
                if model_name:
                    raw_manifest["modelUrl"] = f"{self.cfg.base_url}/models/{model_name}"
            payload_bytes = (json.dumps(raw_manifest, indent=2) + "\n").encode("utf-8")
            etag = f'"{hashlib.sha256(payload_bytes).hexdigest().lower()}"'
            self._serve_bytes(
                payload_bytes,
                content_type="application/json; charset=utf-8",
                etag=etag,
                send_body=send_body,
            )
            return

        total_size = file_path.stat().st_size
        etag = f'"{_sha256_file(file_path)}"'
        content_type = _ALLOWED_CONTENT_TYPES.get(
            file_path.suffix.lower(),
            "application/octet-stream",
        )

        if self._check_not_modified(etag):
            self.send_response(304)
            self.send_header("ETag", etag)
            self.send_header("Cache-Control", "public, max-age=60")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        range_header = self.headers.get("Range")
        if range_header:
            byte_range = _parse_range_header(range_header, total_size)
            if byte_range is None:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{total_size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start, end = byte_range
            length = end - start + 1
            self.send_response(206)
            self.send_header("Content-Type", content_type)
            self.send_header("ETag", etag)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Range", f"bytes {start}-{end}/{total_size}")
            self.send_header("Content-Length", str(length))
            self.send_header("Cache-Control", "public, max-age=300")
            self.end_headers()
            if send_body:
                self._stream_file_range(file_path, start, length)
            return

        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("ETag", etag)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(total_size))
        self.send_header("Cache-Control", "public, max-age=300")
        self.end_headers()
        if send_body:
            self._stream_file_range(file_path, 0, total_size)

    def _serve_bytes(
        self,
        data: bytes,
        *,
        content_type: str,
        etag: str,
        send_body: bool,
    ) -> None:
        if self._check_not_modified(etag):
            self.send_response(304)
            self.send_header("ETag", etag)
            self.send_header("Cache-Control", "public, max-age=60")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        total_size = len(data)
        range_header = self.headers.get("Range")
        if range_header:
            byte_range = _parse_range_header(range_header, total_size)
            if byte_range is None:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{total_size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start, end = byte_range
            slice_bytes = data[start : end + 1]
            self.send_response(206)
            self.send_header("Content-Type", content_type)
            self.send_header("ETag", etag)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Range", f"bytes {start}-{end}/{total_size}")
            self.send_header("Content-Length", str(len(slice_bytes)))
            self.end_headers()
            if send_body:
                self.wfile.write(slice_bytes)
            return

        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("ETag", etag)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(total_size))
        self.send_header("Cache-Control", "public, max-age=60")
        self.end_headers()
        if send_body:
            self.wfile.write(data)

    def _check_not_modified(self, etag: str) -> bool:
        incoming = _parse_if_none_match(self.headers.get("If-None-Match"))
        return "*" in incoming or etag in incoming

    def _stream_file_range(self, path: Path, offset: int, remaining: int) -> None:
        with path.open("rb") as fh:
            fh.seek(offset)
            while remaining > 0:
                to_read = min(CHUNK_SIZE, remaining)
                chunk = fh.read(to_read)
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)

    def _send_error_json(self, code: int, message: str) -> None:
        body = json.dumps({"error": message}).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class SaraPackHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        server_address: tuple[str, int],
        config: SaraPackServerConfig,
    ) -> None:
        self.pack_config = config
        super().__init__(server_address, _SaraPackHandler)


def _exercise_server(base: str, pack_path: Path, model_path: Path, manifest_path: Path) -> None:
    import urllib.error
    import urllib.request

    pack_sha = _sha256_file(pack_path)
    pack_size = pack_path.stat().st_size
    model_sha = _sha256_file(model_path)
    model_size = model_path.stat().st_size
    model_head_slice = model_path.read_bytes()[10:110]

    # 1. GET manifest.json -> 200 + ETag + Content-Length
    with urllib.request.urlopen(f"{base}/manifest.json", timeout=5) as resp:
        assert resp.status == 200
        etag = resp.headers["ETag"]
        assert etag
        raw_m = resp.read()
        assert int(resp.headers["Content-Length"]) == len(raw_m)
        parsed_m = json.loads(raw_m.decode("utf-8"))
        assert parsed_m["sha256"] == pack_sha, f"pack sha mismatch: {parsed_m.get('sha256')} != {pack_sha}"
        assert parsed_m["modelSha256"] == model_sha, f"model sha mismatch: {parsed_m.get('modelSha256')} != {model_sha}"

    # 2. If-None-Match -> 304 Not Modified
    req_304 = urllib.request.Request(
        f"{base}/manifest.json",
        headers={"If-None-Match": etag},
    )
    try:
        urllib.request.urlopen(req_304, timeout=5)
        raise AssertionError("Expected 304 Not Modified")
    except urllib.error.HTTPError as err:
        assert err.code == 304

    # 3. GET pack & verify SHA-256
    with urllib.request.urlopen(parsed_m["packUrl"], timeout=10) as resp:
        assert resp.status == 200
        assert int(resp.headers["Content-Length"]) == pack_size
        h = hashlib.sha256()
        while True:
            chunk = resp.read(CHUNK_SIZE)
            if not chunk:
                break
            h.update(chunk)
        assert h.hexdigest() == pack_sha

    # 4. GET model & verify SHA-256 (streamed)
    with urllib.request.urlopen(parsed_m["modelUrl"], timeout=20) as resp:
        assert resp.status == 200
        assert int(resp.headers["Content-Length"]) == model_size
        h = hashlib.sha256()
        while True:
            chunk = resp.read(CHUNK_SIZE)
            if not chunk:
                break
            h.update(chunk)
        assert h.hexdigest() == model_sha

    # 5. Range request -> 206 Partial Content
    req_range = urllib.request.Request(
        parsed_m["modelUrl"],
        headers={"Range": "bytes=10-109"},
    )
    with urllib.request.urlopen(req_range, timeout=5) as resp:
        assert resp.status == 206
        slice_data = resp.read()
        assert len(slice_data) == 100
        assert slice_data == model_head_slice
        assert resp.headers["Content-Range"] == f"bytes 10-109/{model_size}"

    # 6. HEAD request -> 200 with Content-Length, 0 body
    req_head = urllib.request.Request(parsed_m["modelUrl"], method="HEAD")
    with urllib.request.urlopen(req_head, timeout=5) as resp:
        assert resp.status == 200
        assert int(resp.headers["Content-Length"]) == model_size
        assert resp.read() == b""

    # 7. Path traversal / unknown route -> 404
    try:
        urllib.request.urlopen(f"{base}/../etc/passwd", timeout=5)
        raise AssertionError("Expected 404")
    except urllib.error.HTTPError as err:
        assert err.code == 404


def run_smoke_test(dist_dir: Path | None = None) -> None:
    """Runs an end-to-end HTTP smoke check against real dist artifacts or synthetic fallback."""
    import threading

    real_root = dist_dir.resolve() if dist_dir else None
    has_real = bool(
        real_root
        and (real_root / "manifest.json").is_file()
        and (real_root / "packs/extended_indian_finance.pack.gz").is_file()
        and (real_root / "models/goalx-sara-nlu-v1.zip").is_file()
    )

    if has_real and real_root is not None:
        pack_path = real_root / "packs/extended_indian_finance.pack.gz"
        model_path = real_root / "models/goalx-sara-nlu-v1.zip"
        manifest_path = real_root / "manifest.json"
        cfg = SaraPackServerConfig(dist_dir=real_root, quiet=True)
        server = SaraPackHTTPServer(("127.0.0.1", 0), cfg)
        port = server.server_address[1]
        cfg.base_url = f"http://127.0.0.1:{port}"
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            _exercise_server(f"http://127.0.0.1:{port}", pack_path, model_path, manifest_path)
            print(
                f"OK: pack_server smoke test passed against REAL dist ({real_root}) "
                f"on port {port} (200, ETag/304, 206 Range, HEAD, SHA-256, traversal block)."
            )
        finally:
            server.shutdown()
            server.server_close()
        return

    with tempfile.TemporaryDirectory(prefix="sara_pack_smoke_") as tmp:
        root = Path(tmp)
        (root / "packs").mkdir(parents=True)
        (root / "models").mkdir(parents=True)

        pack_payload = b"gzip-pack-sample-" * 1024
        model_payload = b"zip-model-sample-" * 4096
        pack_path = root / "packs/extended_indian_finance.pack.gz"
        model_path = root / "models/goalx-sara-nlu-v1.zip"
        pack_path.write_bytes(pack_payload)
        model_path.write_bytes(model_payload)

        pack_sha = hashlib.sha256(pack_payload).hexdigest()
        model_sha = hashlib.sha256(model_payload).hexdigest()

        cfg = SaraPackServerConfig(dist_dir=root, quiet=True)
        server = SaraPackHTTPServer(("127.0.0.1", 0), cfg)
        port = server.server_address[1]
        cfg.base_url = f"http://127.0.0.1:{port}"

        manifest_obj = {
            "packId": "extended_indian_finance",
            "version": 2,
            "sha256": pack_sha,
            "storageBytes": len(pack_payload),
            "packUrl": f"http://127.0.0.1:{port}/packs/extended_indian_finance.pack.gz",
            "effectiveFyCoverage": "FY 2026-27",
            "modelId": "goalx-sara-nlu-v1",
            "modelVersion": 1,
            "modelUrl": f"http://127.0.0.1:{port}/models/goalx-sara-nlu-v1.zip",
            "modelSha256": model_sha,
            "modelSizeBytes": len(model_payload),
        }
        manifest_path = root / "manifest.json"
        manifest_path.write_text(
            json.dumps(manifest_obj, indent=2) + "\n",
            encoding="utf-8",
        )

        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            _exercise_server(f"http://127.0.0.1:{port}", pack_path, model_path, manifest_path)
            print(
                f"OK: pack_server smoke test passed (synthetic) on port {port} "
                f"(200, ETag/304, 206 Range, HEAD, SHA-256, traversal block)."
            )
        finally:
            server.shutdown()
            server.server_close()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Serve GoalX Sara KB packs and ONNX NLU model bundles over HTTP."
    )
    parser.add_argument(
        "--bind",
        default="127.0.0.1",
        help="Bind interface IP (default: 127.0.0.1; use 0.0.0.0 for LAN/device)",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=8787,
        help="Listening TCP port (default: 8787)",
    )
    parser.add_argument(
        "--dist-dir",
        default="tool/sara_kb/dist",
        help="Directory containing manifest.json, packs/, and models/",
    )
    parser.add_argument(
        "--base-url",
        default=None,
        help="Optional base URL to rewrite packUrl/modelUrl inside served manifest.json",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="Suppress per-request access logging",
    )
    parser.add_argument(
        "--smoke-test",
        action="store_true",
        help="Run built-in HTTP smoke test and exit",
    )
    args = parser.parse_args(argv)

    if args.smoke_test:
        run_smoke_test(Path(args.dist_dir))
        return 0

    dist_dir = Path(args.dist_dir)
    if not dist_dir.exists():
        print(f"ERROR: dist directory does not exist: {dist_dir}", file=sys.stderr)
        return 2

    cfg = SaraPackServerConfig(
        dist_dir=dist_dir,
        base_url=args.base_url,
        quiet=args.quiet,
    )
    server = SaraPackHTTPServer((args.bind, args.port), cfg)
    actual_port = server.server_address[1]
    print(
        f"Serving GoalX Sara KB & models from {cfg.dist_dir} "
        f"on http://{args.bind}:{actual_port}/manifest.json",
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down Sara pack server.", flush=True)
    finally:
        server.shutdown()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
