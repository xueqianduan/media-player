import errno
import hashlib
import http.client
import json
import logging
import re
import socket
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, unquote

from magnet_drive_cache import (
    BLOCK_SIZE,
    FIRST_CHUNK_BYTES,
    READ_AHEAD,
    DriveCacheError,
    DriveClientCancelled,
    DriveFile,
    DriveStreamCache,
)
from magnet_jobs import Jobs, Worker, handler_for, socket_client_disconnected


def wait_for(predicate, timeout=5.0, interval=0.02):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = predicate()
        if result:
            return result
        time.sleep(interval)
    return False


class FakeDrive:
    def __init__(self, serve_url):
        self.serve_url = serve_url

    def stream_relative(self, drive_path):
        return drive_path.lstrip("/")


class ControllableOrigin:
    """Thread-safe mock Drive HTTP origin with per-request pacing, pausing, and fault injection."""

    def __init__(self, files, *, etags=None, modified=None):
        self.lock = threading.Lock()
        self.files = dict(files)
        self.etags = dict(etags or {name: f'"{name}-v1"' for name in files})
        self.modified = dict(modified or {})
        self.requests = []
        self.active_handlers = 0
        self.rules = []  # list of callables(info) -> dict of behavior overrides
        self.server = None
        self.thread = None

    @property
    def url(self):
        return f"http://127.0.0.1:{self.server.server_port}"

    def add_rule(self, rule):
        with self.lock:
            self.rules.append(rule)

    def clear_rules(self):
        with self.lock:
            self.rules.clear()

    def set_file(self, path, data, *, etag=None, modified=None):
        with self.lock:
            self.files[path] = data
            if etag is not None:
                self.etags[path] = etag
            elif path in self.etags:
                del self.etags[path]
            if modified is not None:
                self.modified[path] = modified
            elif path in self.modified:
                del self.modified[path]

    def __enter__(self):
        origin = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.0"

            def log_message(self, *_):
                pass

            def do_HEAD(self):
                self._serve(head=True)

            def do_GET(self):
                self._serve(head=False)

            def _serve(self, head):
                path = unquote(self.path.lstrip("/"))
                range_header = self.headers.get("Range")
                with origin.lock:
                    origin.active_handlers += 1
                    data = origin.files.get(path)
                    etag = origin.etags.get(path)
                    modified = origin.modified.get(path)
                    rules = list(origin.rules)
                try:
                    if data is None:
                        self.send_response(404)
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                        return
                    size = len(data)
                    partial = False
                    if range_header:
                        match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
                        if match is None:
                            self.send_response(416)
                            self.send_header("Content-Range", f"bytes */{size}")
                            self.send_header("Content-Length", "0")
                            self.end_headers()
                            return
                        start = int(match.group(1))
                        end = int(match.group(2)) if match.group(2) else size - 1
                        if start >= size or end < start:
                            with origin.lock:
                                origin.requests.append((self.command, path, start, end, 416))
                            self.send_response(416)
                            self.send_header("Content-Range", f"bytes */{size}")
                            self.send_header("Content-Length", "0")
                            self.end_headers()
                            return
                        end = min(end, size - 1)
                        partial = True
                    else:
                        start = 0
                        end = size - 1

                    info = {
                        "method": self.command,
                        "path": path,
                        "start": start,
                        "end": end,
                        "size": size,
                        "range": range_header,
                    }
                    behavior = {}
                    for rule in rules:
                        override = rule(info)
                        if override:
                            behavior.update(override)
                            break

                    status = behavior.get("status", 206 if partial else 200)
                    on_exit = behavior.get("on_exit")
                    with origin.lock:
                        origin.requests.append((self.command, path, start, end, status))

                    try:
                        wait_headers = behavior.get("wait_before_headers")
                        if wait_headers is not None:
                            if behavior.get("on_headers_wait") is not None:
                                behavior["on_headers_wait"].set()
                            deadline = time.monotonic() + 10.0
                            while not wait_headers.is_set() and time.monotonic() < deadline:
                                if wait_headers.wait(timeout=0.05):
                                    break
                                self.connection.setblocking(False)
                                try:
                                    peek = self.connection.recv(1)
                                    if peek == b"":
                                        self.close_connection = True
                                        return
                                except BlockingIOError:
                                    pass
                                except OSError:
                                    self.close_connection = True
                                    return
                                finally:
                                    self.connection.setblocking(True)
                        if status not in (200, 206):
                            self.send_response(status)
                            self.send_header("Content-Length", "0")
                            self.end_headers()
                            return

                        payload = data[start:end + 1]
                        self.send_response(status)
                        if partial:
                            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
                        self.send_header("Content-Length", str(len(payload)))
                        self.send_header("Accept-Ranges", "bytes")
                        if not behavior.get("omit_version"):
                            if etag:
                                self.send_header("ETag", etag)
                            if modified:
                                self.send_header("Last-Modified", modified)
                        self.end_headers()
                        if head:
                            return

                        pause_after = behavior.get("pause_after")
                        pause_event = behavior.get("pause_event")
                        on_paused = behavior.get("on_paused")
                        truncate_after = behavior.get("truncate_after")

                        sent = 0
                        step = 64 * 1024
                        while sent < len(payload):
                            limit = len(payload)
                            if truncate_after is not None:
                                limit = min(limit, truncate_after)
                            if pause_after is not None and sent < pause_after:
                                limit = min(limit, pause_after)
                            chunk_end = min(limit, sent + step)
                            if chunk_end > sent:
                                self.wfile.write(payload[sent:chunk_end])
                                self.wfile.flush()
                                sent = chunk_end
                            if truncate_after is not None and sent >= truncate_after:
                                self.close_connection = True
                                return
                            if pause_after is not None and sent == pause_after and pause_event is not None:
                                if on_paused is not None:
                                    on_paused.set()
                                deadline = time.monotonic() + 10.0
                                while not pause_event.is_set() and time.monotonic() < deadline:
                                    if pause_event.wait(timeout=0.05):
                                        break
                                    self.connection.setblocking(False)
                                    try:
                                        peek = self.connection.recv(1)
                                        if peek == b"":
                                            self.close_connection = True
                                            return
                                    except BlockingIOError:
                                        pass
                                    except OSError:
                                        self.close_connection = True
                                        return
                                    finally:
                                        self.connection.setblocking(True)
                                pause_after = None
                    except (BrokenPipeError, ConnectionError, OSError):
                        self.close_connection = True
                    finally:
                        if on_exit is not None:
                            on_exit.set()
                finally:
                    with origin.lock:
                        origin.active_handlers -= 1

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=3)


class DriveStreamServerFixture:
    def __init__(self, origin, temp_dir, *, capacity=None, timeout=12):
        self.root = Path(temp_dir)
        self.jobs = Jobs(self.root / "jobs.sqlite3")
        self.downloads = self.root / "downloads"
        self.downloads.mkdir(exist_ok=True)
        kwargs = {"timeout": timeout}
        if capacity is not None:
            kwargs["capacity"] = capacity
        self.cache = DriveStreamCache(origin.url, self.root / "drive-stream-cache", **kwargs)
        self.worker = Worker(
            self.jobs,
            None,
            FakeDrive(origin.url),
            self.downloads,
            None,
            self.cache,
        )
        self.api = ThreadingHTTPServer(
            ("127.0.0.1", 0),
            handler_for(self.worker, b"Bearer test-secret-token"),
        )
        self.thread = threading.Thread(target=self.api.serve_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.cache.close()
        self.api.shutdown()
        self.api.server_close()
        self.thread.join(timeout=3)

    def connect(self, timeout=10):
        return http.client.HTTPConnection(*self.api.server_address, timeout=timeout)

    def auth_headers(self, extra=None):
        headers = {"Authorization": "Bearer test-secret-token"}
        if extra:
            headers.update(extra)
        return headers


class DriveStreamCacheTest(unittest.TestCase):
    def test_early_first_chunk_forwarding_and_prefetch_continuation(self):
        video = hashlib.shake_256(b"early-first-chunk").digest(3 * BLOCK_SIZE + 54321)
        paused = threading.Event()
        release = threading.Event()
        prefetch_started = threading.Event()

        with ControllableOrigin({"movie.mkv": video}) as origin:
            def rule(info):
                if info["path"] == "movie.mkv" and info["start"] == 0:
                    return {
                        "pause_after": FIRST_CHUNK_BYTES,
                        "pause_event": release,
                        "on_paused": paused,
                    }
                if info["path"] == "movie.mkv" and info["start"] == BLOCK_SIZE:
                    prefetch_started.set()
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                conn = srv.connect(timeout=10)
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=movie.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.getheader("Content-Range"), f"bytes 0-{len(video) - 1}/{len(video)}")
                    self.assertEqual(int(resp.getheader("Content-Length")), len(video))

                    # First 256 KiB must arrive while the origin is still paused on the rest of block 0.
                    first = resp.read(FIRST_CHUNK_BYTES)
                    self.assertEqual(first, video[:FIRST_CHUNK_BYTES])
                    self.assertTrue(paused.is_set())
                    self.assertFalse(release.is_set())
                    # Background prefetch for block 1 starts as soon as first bytes are ready.
                    self.assertTrue(prefetch_started.wait(timeout=3.0))

                    release.set()
                    rest = resp.read()
                    self.assertEqual(first + rest, video)
                finally:
                    release.set()
                    conn.close()

                file = srv.cache.fresh_file("movie.mkv")
                self.assertIsNotNone(file)
                self.assertTrue(
                    wait_for(
                        lambda: (
                            ("movie.mkv", file, 0) in srv.cache.blocks
                            and ("movie.mkv", file, BLOCK_SIZE) in srv.cache.blocks
                        ),
                        timeout=3.0,
                    )
                )

    def test_alignment_partial_first_block_cross_block_eof_and_full_get(self):
        video = hashlib.shake_256(b"alignment-fixture").digest(4 * BLOCK_SIZE + 123456)
        tail_video = hashlib.shake_256(b"tail-alignment-fixture").digest(2 * BLOCK_SIZE + 123456)
        with ControllableOrigin({"sample.mkv": video, "tail.mkv": tail_video}) as origin:
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                # 1. Mid-block seek spanning across multiple blocks: exact origin start, partial first block NOT cached.
                seek_start = BLOCK_SIZE + 700_000
                seek_end = 3 * BLOCK_SIZE + 50_000
                conn = srv.connect()
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=sample.mkv",
                        headers=srv.auth_headers({"Range": f"bytes={seek_start}-{seek_end}"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(
                        resp.getheader("Content-Range"),
                        f"bytes {seek_start}-{seek_end}/{len(video)}",
                    )
                    self.assertEqual(int(resp.getheader("Content-Length")), seek_end - seek_start + 1)
                    body = resp.read()
                    self.assertEqual(body, video[seek_start:seek_end + 1])
                finally:
                    conn.close()

                with origin.lock:
                    first_req = origin.requests[0]
                self.assertEqual(first_req[:4], ("GET", "sample.mkv", seek_start, 2 * BLOCK_SIZE - 1))
                file = srv.cache.fresh_file("sample.mkv")
                self.assertTrue(
                    wait_for(
                        lambda: (
                            ("sample.mkv", file, 2 * BLOCK_SIZE) in srv.cache.blocks
                            and ("sample.mkv", file, 3 * BLOCK_SIZE) in srv.cache.blocks
                        ),
                        timeout=3.0,
                    )
                )
                self.assertNotIn(("sample.mkv", file, BLOCK_SIZE), srv.cache.blocks)

                # 2. Cold unaligned tail seek near EOF on a fresh file: exact bytes, final block NOT cached.
                tail_start = 2 * BLOCK_SIZE + 50_000
                conn = srv.connect()
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=tail.mkv",
                        headers=srv.auth_headers({"Range": f"bytes={tail_start}-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(
                        resp.getheader("Content-Range"),
                        f"bytes {tail_start}-{len(tail_video) - 1}/{len(tail_video)}",
                    )
                    self.assertEqual(resp.read(), tail_video[tail_start:])
                finally:
                    conn.close()
                tail_file = srv.cache.fresh_file("tail.mkv")
                self.assertNotIn(("tail.mkv", tail_file, 2 * BLOCK_SIZE), srv.cache.blocks)

                # 3. Aligned final block request IS cached with exact tail length once background publish finishes.
                conn = srv.connect()
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=tail.mkv",
                        headers=srv.auth_headers({"Range": f"bytes={2 * BLOCK_SIZE}-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(
                        resp.getheader("Content-Range"),
                        f"bytes {2 * BLOCK_SIZE}-{len(tail_video) - 1}/{len(tail_video)}",
                    )
                    self.assertEqual(
                        int(resp.getheader("Content-Length")),
                        len(tail_video) - 2 * BLOCK_SIZE,
                    )
                    self.assertEqual(resp.read(), tail_video[2 * BLOCK_SIZE:])
                finally:
                    conn.close()
                self.assertTrue(
                    wait_for(lambda: ("tail.mkv", tail_file, 2 * BLOCK_SIZE) in srv.cache.blocks, timeout=3.0)
                )

                # 4. Full GET without Range header returns 200, no Content-Range, caches aligned blocks & final block.
                conn = srv.connect()
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=sample.mkv",
                        headers=srv.auth_headers(),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 200)
                    self.assertIsNone(resp.getheader("Content-Range"))
                    self.assertEqual(int(resp.getheader("Content-Length")), len(video))
                    self.assertEqual(resp.read(), video)
                finally:
                    conn.close()
                self.assertTrue(
                    wait_for(
                        lambda: all(("sample.mkv", file, pos) in srv.cache.blocks for pos in range(0, len(video), BLOCK_SIZE)),
                        timeout=3.0,
                    )
                )

    def test_foreground_preempts_saturated_background_and_rapid_seek_succeeds(self):
        bg1 = hashlib.shake_256(b"bg-1").digest(3 * BLOCK_SIZE)
        bg2 = hashlib.shake_256(b"bg-2").digest(3 * BLOCK_SIZE)
        target = hashlib.shake_256(b"target-video").digest(5 * BLOCK_SIZE + 999)
        bg1_paused = threading.Event()
        bg2_paused = threading.Event()
        release_bg = threading.Event()

        with ControllableOrigin({"bg1.mkv": bg1, "bg2.mkv": bg2, "target.mkv": target}) as origin:
            def rule(info):
                if info["path"] == "bg1.mkv" and info["start"] == BLOCK_SIZE:
                    return {"pause_after": 64 * 1024, "pause_event": release_bg, "on_paused": bg1_paused}
                if info["path"] == "bg2.mkv" and info["start"] == BLOCK_SIZE:
                    return {"pause_after": 64 * 1024, "pause_event": release_bg, "on_paused": bg2_paused}
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                try:
                    # Trigger two background prefetches that occupy both background worker slots.
                    with srv.cache.open_stream("bg1.mkv", 0, BLOCK_SIZE - 1) as s1:
                        while s1.pos <= s1.end:
                            s1.next_chunk()
                        s1.mark_completed()
                    with srv.cache.open_stream("bg2.mkv", 0, BLOCK_SIZE - 1) as s2:
                        while s2.pos <= s2.end:
                            s2.next_chunk()
                        s2.mark_completed()
                    self.assertTrue(bg1_paused.wait(timeout=3.0))
                    self.assertTrue(bg2_paused.wait(timeout=3.0))

                    # Both background slots are completely blocked; foreground cold read must still succeed immediately!
                    conn = srv.connect(timeout=5)
                    try:
                        conn.request(
                            "GET",
                            "/magnet/drive/stream?path=target.mkv",
                            headers=srv.auth_headers({"Range": "bytes=0-"}),
                        )
                        resp = conn.getresponse()
                        self.assertEqual(resp.status, 206)
                        self.assertEqual(resp.read(FIRST_CHUNK_BYTES), target[:FIRST_CHUNK_BYTES])
                    finally:
                        conn.close()

                    # Rapid drags: abort earlier seeks and finish on the final seek offset.
                    for jump in (BLOCK_SIZE + 123, 2 * BLOCK_SIZE + 456):
                        conn = srv.connect(timeout=5)
                        conn.request(
                            "GET",
                            "/magnet/drive/stream?path=target.mkv",
                            headers=srv.auth_headers({"Range": f"bytes={jump}-"}),
                        )
                        resp = conn.getresponse()
                        self.assertEqual(resp.status, 206)
                        self.assertEqual(resp.read(FIRST_CHUNK_BYTES), target[jump:jump + FIRST_CHUNK_BYTES])
                        conn.close()

                    final_jump = 3 * BLOCK_SIZE + 789
                    conn = srv.connect(timeout=5)
                    try:
                        conn.request(
                            "GET",
                            "/magnet/drive/stream?path=target.mkv",
                            headers=srv.auth_headers({"Range": f"bytes={final_jump}-"}),
                        )
                        resp = conn.getresponse()
                        self.assertEqual(resp.status, 206)
                        self.assertEqual(resp.read(), target[final_jump:])
                    finally:
                        conn.close()
                finally:
                    release_bg.set()

    def test_queued_background_prefetch_is_promoted_to_foreground(self):
        bg1 = hashlib.shake_256(b"q-bg1").digest(3 * BLOCK_SIZE)
        bg2 = hashlib.shake_256(b"q-bg2").digest(3 * BLOCK_SIZE)
        video = hashlib.shake_256(b"promoted-video").digest(3 * BLOCK_SIZE)
        bg1_paused = threading.Event()
        bg2_paused = threading.Event()
        release_bg = threading.Event()

        with ControllableOrigin({"bg1.mkv": bg1, "bg2.mkv": bg2, "promo.mkv": video}) as origin:
            def rule(info):
                if info["path"] == "bg1.mkv" and info["start"] == BLOCK_SIZE:
                    return {"pause_after": 64 * 1024, "pause_event": release_bg, "on_paused": bg1_paused}
                if info["path"] == "bg2.mkv" and info["start"] == BLOCK_SIZE:
                    return {"pause_after": 64 * 1024, "pause_event": release_bg, "on_paused": bg2_paused}
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory:
                cache = DriveStreamCache(origin.url, Path(directory))
                try:
                    # Occupy both background slots.
                    with cache.open_stream("bg1.mkv", 0, BLOCK_SIZE - 1) as s1:
                        while s1.pos <= s1.end:
                            s1.next_chunk()
                        s1.mark_completed()
                    with cache.open_stream("bg2.mkv", 0, BLOCK_SIZE - 1) as s2:
                        while s2.pos <= s2.end:
                            s2.next_chunk()
                        s2.mark_completed()
                    self.assertTrue(bg1_paused.wait(timeout=3.0))
                    self.assertTrue(bg2_paused.wait(timeout=3.0))

                    # Read block 0 of promo.mkv, which queues background prefetch [BLOCK_SIZE, 3*BLOCK_SIZE)
                    # behind the two busy background workers.
                    with cache.open_stream("promo.mkv", 0, BLOCK_SIZE - 1) as s:
                        while s.pos <= s.end:
                            s.next_chunk()
                        s.mark_completed()

                    with cache.condition:
                        queued = [
                            f for f in cache.fetches.get("promo.mkv", ())
                            if not f.foreground and not f.started and f.start == BLOCK_SIZE
                        ]
                    self.assertEqual(len(queued), 1)

                    # Now playback needs BLOCK_SIZE: the queued background task must be promoted to foreground!
                    with cache.open_stream("promo.mkv", BLOCK_SIZE, 2 * BLOCK_SIZE - 1) as promoted_stream:
                        self.assertTrue(promoted_stream.metrics.promoted)
                        chunks = [promoted_stream.first_chunk]
                        while promoted_stream.pos <= promoted_stream.end:
                            chunks.append(promoted_stream.next_chunk())
                        promoted_stream.mark_completed()
                    self.assertEqual(b"".join(chunks), video[BLOCK_SIZE:2 * BLOCK_SIZE])
                finally:
                    release_bg.set()
                    cache.close()

    def test_reuses_inflight_foreground_fetch_without_duplicate_origin_request(self):
        video = hashlib.shake_256(b"shared-fg").digest(2 * BLOCK_SIZE)
        paused = threading.Event()
        release = threading.Event()

        with ControllableOrigin({"shared.mkv": video}) as origin:
            def rule(info):
                if info["path"] == "shared.mkv" and info["start"] == 0:
                    return {
                        "pause_after": 64 * 1024,
                        "pause_event": release,
                        "on_paused": paused,
                    }
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory:
                cache = DriveStreamCache(origin.url, Path(directory))
                try:
                    results = {}

                    def worker(name):
                        with cache.open_stream("shared.mkv", 0, BLOCK_SIZE - 1) as stream:
                            buf = [stream.first_chunk]
                            while stream.pos <= stream.end:
                                buf.append(stream.next_chunk())
                            stream.mark_completed()
                            results[name] = (b"".join(buf), stream.metrics.reused_fetch)

                    t1 = threading.Thread(target=worker, args=("first",))
                    t1.start()
                    self.assertTrue(paused.wait(timeout=3.0))

                    t2 = threading.Thread(target=worker, args=("second",))
                    t2.start()
                    # Wait until second reader attaches to the same fetch.
                    self.assertTrue(
                        wait_for(
                            lambda: any(
                                f.foreground and f.waiters >= 2
                                for f in cache.fetches.get("shared.mkv", ())
                            )
                        )
                    )
                    release.set()
                    t1.join(timeout=5.0)
                    t2.join(timeout=5.0)

                    self.assertEqual(results["first"][0], video[:BLOCK_SIZE])
                    self.assertEqual(results["second"][0], video[:BLOCK_SIZE])
                    self.assertTrue(results["second"][1])
                    with origin.lock:
                        zero_requests = [r for r in origin.requests if r[1] == "shared.mkv" and r[2] == 0]
                    self.assertEqual(len(zero_requests), 1)
                finally:
                    release.set()
                    cache.close()

    def test_disconnect_cancels_orphan_prefetch_while_other_active_stream_continues(self):
        video_a = hashlib.shake_256(b"orphan-a").digest(6 * BLOCK_SIZE)
        video_b = hashlib.shake_256(b"active-b").digest(4 * BLOCK_SIZE)
        bg_a_paused = threading.Event()
        bg_a_exited = threading.Event()
        release_all = threading.Event()

        with ControllableOrigin({"a.mkv": video_a, "b.mkv": video_b}) as origin:
            def rule(info):
                if info["path"] == "a.mkv" and info["start"] == BLOCK_SIZE:
                    return {
                        "pause_after": 64 * 1024,
                        "pause_event": release_all,
                        "on_paused": bg_a_paused,
                        "on_exit": bg_a_exited,
                    }
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                try:
                    # Open two concurrent active HTTP streams on b.mkv at different offsets.
                    conn_b1 = srv.connect(timeout=10)
                    conn_b1.request(
                        "GET",
                        "/magnet/drive/stream?path=b.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp_b1 = conn_b1.getresponse()
                    self.assertEqual(resp_b1.status, 206)
                    first_b1 = resp_b1.read(FIRST_CHUNK_BYTES)
                    self.assertEqual(first_b1, video_b[:FIRST_CHUNK_BYTES])

                    conn_b2 = srv.connect(timeout=10)
                    conn_b2.request(
                        "GET",
                        "/magnet/drive/stream?path=b.mkv",
                        headers=srv.auth_headers({"Range": f"bytes={2 * BLOCK_SIZE + 1234}-"}),
                    )
                    resp_b2 = conn_b2.getresponse()
                    self.assertEqual(resp_b2.status, 206)
                    first_b2 = resp_b2.read(FIRST_CHUNK_BYTES)
                    self.assertEqual(first_b2, video_b[2 * BLOCK_SIZE + 1234:2 * BLOCK_SIZE + 1234 + FIRST_CHUNK_BYTES])

                    # Open Stream A via cache.open_stream and disconnect early after bg_a starts.
                    stream_a = srv.cache.open_stream("a.mkv", 0)
                    self.assertEqual(stream_a.first_chunk, video_a[:FIRST_CHUNK_BYTES])
                    self.assertTrue(bg_a_paused.wait(timeout=3.0))

                    # Abort Stream A without calling mark_completed(): consumerless prefetch for a.mkv must exit!
                    stream_a.close(aborted=True)
                    self.assertTrue(bg_a_exited.wait(timeout=3.0))
                    self.assertTrue(
                        wait_for(lambda: not srv.cache.fetches.get("a.mkv"), timeout=3.0)
                    )

                    # Close conn_b1 early (simulating old connection disconnect) while conn_b2 keeps reading.
                    conn_b1.close()
                    rest_b2 = resp_b2.read()
                    self.assertEqual(first_b2 + rest_b2, video_b[2 * BLOCK_SIZE + 1234:])
                    conn_b2.close()
                finally:
                    release_all.set()

    def test_compatibility_head_small_range_416_missing_version_logging_and_jobs(self):
        video = hashlib.shake_256(b"compat-video").digest(2 * BLOCK_SIZE + 5000)
        unversioned = hashlib.shake_256(b"no-etag-video").digest(2 * BLOCK_SIZE + 1234)
        secret_path = "private-dir/secret-title.mkv"

        with ControllableOrigin(
            {secret_path: video, "noversion.mkv": unversioned},
            etags={secret_path: '"compat-v1"'},
            modified={},
        ) as origin:
            origin.add_rule(lambda info: {"omit_version": True} if info["path"] == "noversion.mkv" else None)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                # Capture logs from magnet-jobs to verify metrics and privacy redaction.
                log_records = []

                class ListHandler(logging.Handler):
                    def emit(self, record):
                        log_records.append(record.getMessage())

                logger = logging.getLogger("magnet-jobs")
                prev_level = logger.level
                logger.setLevel(logging.INFO)
                handler = ListHandler()
                logger.addHandler(handler)
                try:
                    # 1. HEAD request passes through proxy cleanly.
                    conn = srv.connect()
                    conn.request(
                        "HEAD",
                        f"/magnet/drive/stream?path={quote(secret_path)}",
                        headers=srv.auth_headers(),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 200)
                    self.assertEqual(int(resp.getheader("Content-Length")), len(video))
                    self.assertEqual(resp.read(), b"")
                    conn.close()

                    # 2. Cold small index probe passes through without populating cache.
                    conn = srv.connect()
                    conn.request(
                        "GET",
                        f"/magnet/drive/stream?path={quote(secret_path)}",
                        headers=srv.auth_headers({"Range": "bytes=0-4095"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.read(), video[:4096])
                    conn.close()
                    self.assertEqual(len(srv.cache.blocks), 0)

                    # 3. 416 out-of-range on cold metadata.
                    conn = srv.connect()
                    conn.request(
                        "GET",
                        f"/magnet/drive/stream?path={quote(secret_path)}",
                        headers=srv.auth_headers({"Range": f"bytes={len(video) + 100}-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 416)
                    self.assertEqual(resp.getheader("Content-Range"), f"bytes */{len(video)}")
                    self.assertEqual(resp.read(), b"")
                    conn.close()

                    # 4. Warm cache with a playback range, then verify cached small range hits cache without origin call.
                    conn = srv.connect()
                    conn.request(
                        "GET",
                        f"/magnet/drive/stream?path={quote(secret_path)}",
                        headers=srv.auth_headers({"Range": f"bytes=0-{BLOCK_SIZE - 1}"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.read(), video[:BLOCK_SIZE])
                    conn.close()

                    self.assertTrue(wait_for(lambda: not srv.cache.fetches, timeout=3.0))
                    with origin.lock:
                        count_before_hit = len(origin.requests)
                    conn = srv.connect()
                    conn.request(
                        "GET",
                        f"/magnet/drive/stream?path={quote(secret_path)}",
                        headers=srv.auth_headers({"Range": "bytes=100-500"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.getheader("Content-Range"), f"bytes 100-500/{len(video)}")
                    self.assertEqual(resp.read(), video[100:501])
                    conn.close()
                    with origin.lock:
                        self.assertEqual(len(origin.requests), count_before_hit)

                    # 5. 416 out-of-range on cached metadata.
                    conn = srv.connect()
                    conn.request(
                        "GET",
                        f"/magnet/drive/stream?path={quote(secret_path)}",
                        headers=srv.auth_headers({"Range": f"bytes={len(video)}-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 416)
                    self.assertEqual(resp.getheader("Content-Range"), f"bytes */{len(video)}")
                    resp.read()
                    conn.close()

                    # 6. Missing version headers (no ETag / Last-Modified) falls back to single-connection proxy.
                    conn = srv.connect()
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=noversion.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.read(), unversioned)
                    conn.close()
                    self.assertIsNone(srv.cache.fresh_file("noversion.mkv"))

                    # 7. Completed Drive-verified job record & /magnet/jobs/{id}/files/0/stream remain intact.
                    magnet = "magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10"
                    job = srv.jobs.submit(magnet)
                    md5_hex = hashlib.md5(video).hexdigest()
                    with srv.jobs.connect() as db:
                        db.execute(
                            "UPDATE jobs SET state='completed', title=?, files=?, uploaded_files=1, "
                            "upload_progress=1.0, uploaded_bytes=?, total_bytes=?, completed_at=? WHERE id=?",
                            (
                                "Verified Movie",
                                json.dumps([
                                    {
                                        "index": 0,
                                        "name": "secret-title.mkv",
                                        "size": len(video),
                                        "md5": md5_hex,
                                        "drive_path": secret_path,
                                    }
                                ]),
                                len(video),
                                len(video),
                                time.time(),
                                job["id"],
                            ),
                        )
                    conn = srv.connect()
                    conn.request("GET", f"/magnet/jobs/{job['id']}", headers=srv.auth_headers())
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 200)
                    job_payload = json.loads(resp.read())
                    self.assertEqual(job_payload["state"], "completed")
                    self.assertEqual(job_payload["files"][0]["md5"], md5_hex)
                    conn.close()

                    conn = srv.connect()
                    conn.request(
                        "GET",
                        f"/magnet/jobs/{job['id']}/files/0/stream",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.read(), video)
                    conn.close()

                    # 8. Verify timing logs exist and omit token, magnet URI, and Drive file path.
                    stream_logs = [m for m in log_records if m.startswith("drive_stream req=")]
                    self.assertTrue(any("hit=True" in m and "first_write_ms=" in m for m in stream_logs))
                    self.assertTrue(any("hit=False" in m and "fg_wait_ms=" in m and "first_ready_ms=" in m for m in stream_logs))
                    for line in stream_logs:
                        self.assertNotIn("test-secret-token", line)
                        self.assertNotIn("private-dir", line)
                        self.assertNotIn("secret-title", line)
                        self.assertNotIn("magnet:?", line)
                finally:
                    logger.removeHandler(handler)
                    logger.setLevel(prev_level)

    def test_truncation_fallback_before_headers_and_abort_after_headers(self):
        video = hashlib.shake_256(b"truncation-fixture").digest(2 * BLOCK_SIZE)

        # Case A: Pre-header failure (origin returns 500 once, then succeeds on proxy_drive fallback).
        with ControllableOrigin({"flaky.mkv": video}) as origin:
            attempts = {"n": 0}

            def pre_header_rule(info):
                if info["path"] == "flaky.mkv":
                    attempts["n"] += 1
                    if attempts["n"] == 1:
                        return {"status": 500}
                return None

            origin.add_rule(pre_header_rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                conn = srv.connect()
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=flaky.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.read(), video)
                finally:
                    conn.close()
                self.assertEqual(attempts["n"], 2)

        # Case B: Post-header truncation closes response early and never caches the truncated block.
        with ControllableOrigin({"cut.mkv": video}) as origin:
            paused = threading.Event()
            release = threading.Event()

            def post_header_rule(info):
                if info["path"] == "cut.mkv" and info["start"] == 0:
                    return {
                        "pause_after": FIRST_CHUNK_BYTES,
                        "pause_event": release,
                        "on_paused": paused,
                        "truncate_after": FIRST_CHUNK_BYTES + 64 * 1024,
                    }
                return None

            origin.add_rule(post_header_rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                conn = srv.connect()
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=cut.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    first = resp.read(FIRST_CHUNK_BYTES)
                    self.assertEqual(first, video[:FIRST_CHUNK_BYTES])
                    release.set()
                    try:
                        rest = resp.read()
                    except http.client.IncompleteRead as exc:
                        rest = exc.partial
                    self.assertLess(len(first) + len(rest), len(video))
                finally:
                    release.set()
                    conn.close()
                self.assertEqual(len(srv.cache.blocks), 0)

    def test_version_change_aborts_stale_stream_and_evicts_old_blocks(self):
        v1 = hashlib.shake_256(b"version-1").digest(3 * BLOCK_SIZE)
        v2 = hashlib.shake_256(b"version-2").digest(3 * BLOCK_SIZE)
        block0_paused = threading.Event()
        release_block0 = threading.Event()
        block1_gate = threading.Event()

        with ControllableOrigin({"changing.mkv": v1}, etags={"changing.mkv": '"v1"'}) as origin:
            def rule(info):
                if info["path"] == "changing.mkv" and info["start"] == 0 and origin.etags.get("changing.mkv") == '"v1"':
                    return {
                        "pause_after": FIRST_CHUNK_BYTES,
                        "pause_event": release_block0,
                        "on_paused": block0_paused,
                    }
                if info["path"] == "changing.mkv" and info["start"] == BLOCK_SIZE:
                    return {"wait_before_headers": block1_gate}
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                conn = srv.connect(timeout=10)
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=changing.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.getheader("ETag"), '"v1"')
                    first = resp.read(FIRST_CHUNK_BYTES)
                    self.assertEqual(first, v1[:FIRST_CHUNK_BYTES])

                    # File changes on Drive to v2 before block 1 is fetched!
                    origin.set_file("changing.mkv", v2, etag='"v2"')
                    release_block0.set()
                    block1_gate.set()

                    try:
                        rest = resp.read()
                    except http.client.IncompleteRead as exc:
                        rest = exc.partial
                    # Stale v1 response must stop rather than serve v2 bytes under v1 headers.
                    self.assertLess(len(first) + len(rest), len(v1))
                finally:
                    release_block0.set()
                    block1_gate.set()
                    conn.close()

                # New request serves v2 cleanly and old v1 blocks have been evicted.
                origin.clear_rules()
                conn = srv.connect()
                try:
                    conn.request(
                        "GET",
                        "/magnet/drive/stream?path=changing.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 206)
                    self.assertEqual(resp.getheader("ETag"), '"v2"')
                    self.assertEqual(resp.read(), v2)
                finally:
                    conn.close()
                for _, cached_file, _ in srv.cache.blocks:
                    self.assertEqual(cached_file.etag, '"v2"')

    def test_close_cancels_active_fetches_and_wakes_waiters(self):
        fg_video = hashlib.shake_256(b"close-fg").digest(2 * BLOCK_SIZE)
        bg_video = hashlib.shake_256(b"close-bg").digest(4 * BLOCK_SIZE)
        fg_paused = threading.Event()
        bg_paused = threading.Event()
        never_release = threading.Event()

        with ControllableOrigin({"hang.mkv": fg_video, "bg.mkv": bg_video}) as origin:
            def rule(info):
                if info["path"] == "hang.mkv":
                    return {
                        "pause_after": 64 * 1024,
                        "pause_event": never_release,
                        "on_paused": fg_paused,
                    }
                if info["path"] == "bg.mkv" and info["start"] == BLOCK_SIZE:
                    return {
                        "pause_after": 64 * 1024,
                        "pause_event": never_release,
                        "on_paused": bg_paused,
                    }
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory:
                cache = DriveStreamCache(origin.url, Path(directory), capacity=4 * BLOCK_SIZE)
                # Start an active background prefetch on bg.mkv.
                with cache.open_stream("bg.mkv", 0, BLOCK_SIZE - 1) as s:
                    while s.pos <= s.end:
                        s.next_chunk()
                    s.mark_completed()
                self.assertTrue(bg_paused.wait(timeout=3.0))

                # Simultaneously start a foreground reader blocked waiting for first bytes on hang.mkv.
                caught = []

                def reader():
                    try:
                        cache.open_stream("hang.mkv", 0)
                    except DriveCacheError as error:
                        caught.append(error)

                thread = threading.Thread(target=reader)
                thread.start()
                self.assertTrue(fg_paused.wait(timeout=3.0))

                t0 = time.monotonic()
                cache.close()
                thread.join(timeout=3.0)
                elapsed = time.monotonic() - t0

                self.assertFalse(thread.is_alive())
                self.assertEqual(len(caught), 1)
                self.assertLess(elapsed, 3.0)
                self.assertEqual(len(cache.slots) + len(cache.blocks), cache.slot_count)

    def test_client_disconnect_before_first_bytes_releases_foreground_slot(self):
        video = hashlib.shake_256(b"disconnect-before-first").digest(4 * BLOCK_SIZE + 777)
        a_waiting = threading.Event()
        a_exited = threading.Event()
        a_never_release = threading.Event()
        b_start = 2 * BLOCK_SIZE + 12345

        with ControllableOrigin({"seek.mkv": video}) as origin:
            def rule(info):
                if info["path"] == "seek.mkv" and info["start"] == 0:
                    return {
                        "wait_before_headers": a_never_release,
                        "on_headers_wait": a_waiting,
                        "on_exit": a_exited,
                    }
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                log_records = []

                class ListHandler(logging.Handler):
                    def emit(self, record):
                        log_records.append(record.getMessage())

                logger = logging.getLogger("magnet-jobs")
                prev_level = logger.level
                logger.setLevel(logging.INFO)
                handler = ListHandler()
                logger.addHandler(handler)
                try:
                    # Client A requests offset 0; origin hangs before headers.
                    conn_a = srv.connect(timeout=5)
                    conn_a.request(
                        "GET",
                        "/magnet/drive/stream?path=seek.mkv",
                        headers=srv.auth_headers({"Range": "bytes=0-"}),
                    )
                    self.assertTrue(a_waiting.wait(timeout=3.0))

                    # Client A disconnects while A's upstream event stays UNSET!
                    conn_a.close()
                    self.assertTrue(a_exited.wait(timeout=3.0))

                    # Client B immediately requests a new offset and must acquire the foreground slot cleanly.
                    conn_b = srv.connect(timeout=5)
                    try:
                        conn_b.request(
                            "GET",
                            "/magnet/drive/stream?path=seek.mkv",
                            headers=srv.auth_headers({"Range": f"bytes={b_start}-"}),
                        )
                        resp_b = conn_b.getresponse()
                        self.assertEqual(resp_b.status, 206)
                        self.assertEqual(
                            resp_b.getheader("Content-Range"),
                            f"bytes {b_start}-{len(video) - 1}/{len(video)}",
                        )
                        first_b = resp_b.read(FIRST_CHUNK_BYTES)
                        self.assertEqual(first_b, video[b_start:b_start + FIRST_CHUNK_BYTES])
                        rest_b = resp_b.read()
                        self.assertEqual(first_b + rest_b, video[b_start:])
                    finally:
                        conn_b.close()

                    # Verify A was cancelled cleanly without triggering a proxy_drive fallback!
                    with origin.lock:
                        zero_requests = [r for r in origin.requests if r[1] == "seek.mkv" and r[2] == 0]
                        b_requests = [r for r in origin.requests if r[1] == "seek.mkv" and r[2] == b_start]
                    self.assertEqual(len(zero_requests), 1)
                    self.assertGreaterEqual(len(b_requests), 1)
                    self.assertTrue(any("stage=first_read cancelled=client" in m for m in log_records))
                    self.assertFalse(any("fallback=proxy" in m for m in log_records))
                finally:
                    logger.removeHandler(handler)
                    logger.setLevel(prev_level)

    def test_socket_client_disconnected_distinguishes_unread_data_from_close(self):
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        try:
            client = socket.create_connection(listener.getsockname(), timeout=2)
            server, _ = listener.accept()
            try:
                # 1. Idle open connection is not disconnected.
                self.assertFalse(socket_client_disconnected(server))

                # 2. Unread incoming data (e.g. pipelined request) is NOT a disconnect and is NOT consumed.
                client.sendall(b"GET /next HTTP/1.1\r\n\r\n")
                self.assertTrue(wait_for(lambda: not socket_client_disconnected(server), timeout=1.0))
                self.assertFalse(socket_client_disconnected(server))
                # The pending bytes must still be intact for reading.
                received = server.recv(64)
                self.assertEqual(received, b"GET /next HTTP/1.1\r\n\r\n")

                # 3. Peer close IS detected as disconnected.
                client.close()
                self.assertTrue(wait_for(lambda: socket_client_disconnected(server), timeout=2.0))
            finally:
                server.close()
                client.close()
        finally:
            listener.close()

    def test_same_file_two_readers_preserve_active_prefetch_until_last_reader_exits(self):
        video = hashlib.shake_256(b"same-file-two-readers").digest(14 * BLOCK_SIZE)
        bg_a_paused = threading.Event()
        bg_a_exited = threading.Event()
        release_bg_a = threading.Event()
        b_offset = 10 * BLOCK_SIZE

        with ControllableOrigin({"shared_movie.mkv": video}) as origin:
            def rule(info):
                if info["path"] == "shared_movie.mkv" and info["start"] == BLOCK_SIZE:
                    return {
                        "pause_after": 64 * 1024,
                        "pause_event": release_bg_a,
                        "on_paused": bg_a_paused,
                        "on_exit": bg_a_exited,
                    }
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory:
                cache = DriveStreamCache(origin.url, Path(directory))
                try:
                    # 1. Reader A opens offset 0 and keeps consuming block 0 while bg_a prefetches [BLOCK_SIZE, ...).
                    stream_a = cache.open_stream("shared_movie.mkv", 0, 3 * BLOCK_SIZE - 1)
                    self.assertEqual(stream_a.first_chunk, video[:FIRST_CHUNK_BYTES])
                    self.assertTrue(bg_a_paused.wait(timeout=3.0))

                    # 2. Reader B seeks far ahead on the SAME file while A is still active.
                    stream_b = cache.open_stream("shared_movie.mkv", b_offset, 12 * BLOCK_SIZE - 1)
                    self.assertEqual(stream_b.first_chunk, video[b_offset:b_offset + FIRST_CHUNK_BYTES])
                    # A's background prefetch MUST NOT be cancelled while A is still alive!
                    self.assertFalse(bg_a_exited.wait(timeout=0.25))
                    with cache.condition:
                        bg_a = next(
                            (
                                f for f in cache.fetches.get("shared_movie.mkv", ())
                                if not f.foreground and f.start == BLOCK_SIZE
                            ),
                            None,
                        )
                    self.assertIsNotNone(bg_a)
                    self.assertFalse(bg_a.cancelled)

                    # Release bg_a so A can read through its prefetched block 1..2 without re-fetching BLOCK_SIZE.
                    release_bg_a.set()
                    a_chunks = [stream_a.first_chunk]
                    while stream_a.pos <= stream_a.end:
                        a_chunks.append(stream_a.next_chunk())
                    stream_a.mark_completed()
                    stream_a.close()
                    self.assertEqual(b"".join(a_chunks), video[:3 * BLOCK_SIZE])

                    # Reader B finishes its range too.
                    b_chunks = [stream_b.first_chunk]
                    while stream_b.pos <= stream_b.end:
                        b_chunks.append(stream_b.next_chunk())
                    stream_b.mark_completed()
                    stream_b.close()
                    self.assertEqual(b"".join(b_chunks), video[b_offset:12 * BLOCK_SIZE])
                finally:
                    release_bg_a.set()
                    cache.close()

        # Part 2: When the LAST reader covering an old window exits while another distant reader remains,
        # the now-unneeded old prefetch MUST cancel promptly!
        bg_old_paused = threading.Event()
        bg_old_exited = threading.Event()
        never_release_old = threading.Event()

        with ControllableOrigin({"shared_movie2.mkv": video}) as origin:
            def rule2(info):
                if info["path"] == "shared_movie2.mkv" and info["start"] == BLOCK_SIZE:
                    return {
                        "pause_after": 64 * 1024,
                        "pause_event": never_release_old,
                        "on_paused": bg_old_paused,
                        "on_exit": bg_old_exited,
                    }
                return None

            origin.add_rule(rule2)
            with tempfile.TemporaryDirectory() as directory:
                cache = DriveStreamCache(origin.url, Path(directory))
                try:
                    stream_a = cache.open_stream("shared_movie2.mkv", 0, 3 * BLOCK_SIZE - 1)
                    self.assertTrue(bg_old_paused.wait(timeout=3.0))

                    stream_b = cache.open_stream("shared_movie2.mkv", b_offset, 12 * BLOCK_SIZE - 1)
                    self.assertEqual(stream_b.first_chunk, video[b_offset:b_offset + FIRST_CHUNK_BYTES])
                    self.assertFalse(bg_old_exited.wait(timeout=0.2))

                    # Now the last reader covering [BLOCK_SIZE, ...) exits: bg_old must cancel!
                    stream_a.close(aborted=True)
                    self.assertTrue(bg_old_exited.wait(timeout=3.0))

                    # Reader B continues unaffected.
                    b_chunks = [stream_b.first_chunk]
                    while stream_b.pos <= stream_b.end:
                        b_chunks.append(stream_b.next_chunk())
                    stream_b.mark_completed()
                    stream_b.close()
                    self.assertEqual(b"".join(b_chunks), video[b_offset:12 * BLOCK_SIZE])
                finally:
                    never_release_old.set()
                    cache.close()

    def test_out_of_order_stale_version_response_does_not_clobber_newer_version(self):
        v1 = hashlib.shake_256(b"race-v1").digest(3 * BLOCK_SIZE)
        v2 = hashlib.shake_256(b"race-v2").digest(3 * BLOCK_SIZE)
        v1_headers_waiting = threading.Event()
        release_v1 = threading.Event()
        v2_block0_paused = threading.Event()
        release_v2_block0 = threading.Event()

        with ControllableOrigin({"race.mkv": v1}, etags={"race.mkv": '"v1"'}) as origin:
            def rule(info):
                if info["path"] == "race.mkv" and info["start"] == BLOCK_SIZE:
                    return {
                        "wait_before_headers": release_v1,
                        "on_headers_wait": v1_headers_waiting,
                    }
                if info["path"] == "race.mkv" and info["start"] == 0 and origin.etags.get("race.mkv") == '"v2"':
                    return {
                        "pause_after": FIRST_CHUNK_BYTES,
                        "pause_event": release_v2_block0,
                        "on_paused": v2_block0_paused,
                    }
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(origin, directory) as srv:
                try:
                    # 1. Start a v1 background fetch on BLOCK_SIZE and hold it before response headers.
                    with srv.cache.condition:
                        stale_fetch = srv.cache._submit_locked(
                            "race.mkv",
                            BLOCK_SIZE,
                            2 * BLOCK_SIZE,
                            foreground=False,
                            expected_file=None,
                        )
                    self.assertTrue(v1_headers_waiting.wait(timeout=3.0))

                    # 2. Origin updates to v2; a new playback stream confirms v2 and receives first 256 KiB!
                    origin.set_file("race.mkv", v2, etag='"v2"')
                    conn_v2 = srv.connect(timeout=10)
                    try:
                        conn_v2.request(
                            "GET",
                            "/magnet/drive/stream?path=race.mkv",
                            headers=srv.auth_headers({"Range": "bytes=0-"}),
                        )
                        resp_v2 = conn_v2.getresponse()
                        self.assertEqual(resp_v2.status, 206)
                        self.assertEqual(resp_v2.getheader("ETag"), '"v2"')
                        first_v2 = resp_v2.read(FIRST_CHUNK_BYTES)
                        self.assertEqual(first_v2, v2[:FIRST_CHUNK_BYTES])
                        self.assertEqual(srv.cache.fresh_file("race.mkv").etag, '"v2"')

                        # 3. Now release the delayed v1 response while v2 is actively streaming!
                        release_v1.set()
                        self.assertTrue(wait_for(lambda: stale_fetch.done, timeout=3.0))

                        # Metadata must stay v2, and no v1 block may enter the cache.
                        self.assertEqual(srv.cache.fresh_file("race.mkv").etag, '"v2"')
                        for _, cached_file, _ in srv.cache.blocks:
                            self.assertEqual(cached_file.etag, '"v2"')

                        # 4. Ongoing v2 response must complete cleanly with 100% v2 bytes!
                        release_v2_block0.set()
                        rest_v2 = resp_v2.read()
                        self.assertEqual(first_v2 + rest_v2, v2)
                    finally:
                        conn_v2.close()

                    self.assertTrue(wait_for(lambda: not srv.cache.fetches, timeout=3.0))
                    self.assertEqual(srv.cache.fresh_file("race.mkv").etag, '"v2"')
                    for _, cached_file, _ in srv.cache.blocks:
                        self.assertEqual(cached_file.etag, '"v2"')
                finally:
                    release_v1.set()
                    release_v2_block0.set()

    def test_cache_write_enospc_still_serves_valid_video_and_recovers(self):
        video = hashlib.shake_256(b"enospc-fixture").digest(2 * BLOCK_SIZE + 54321)
        paused = threading.Event()
        release = threading.Event()

        with ControllableOrigin({"diskfull.mkv": video}) as origin:
            def rule(info):
                if info["path"] == "diskfull.mkv" and info["start"] == 0:
                    return {
                        "pause_after": FIRST_CHUNK_BYTES,
                        "pause_event": release,
                        "on_paused": paused,
                    }
                return None

            origin.add_rule(rule)
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(
                origin, directory, capacity=3 * BLOCK_SIZE
            ) as srv:
                cache_dir = Path(directory) / "drive-stream-cache"
                inject_enospc = {"active": True}
                real_slot_path = srv.cache.slot_path

                class EnospcPath:
                    def __init__(self, real_path):
                        self._real = real_path

                    def write_bytes(self, payload):
                        if inject_enospc["active"]:
                            # Leave partial residue to prove put() cleans it up.
                            self._real.write_bytes(payload[:1024])
                            raise OSError(errno.ENOSPC, "No space left on device")
                        return self._real.write_bytes(payload)

                    def read_bytes(self):
                        return self._real.read_bytes()

                    def unlink(self, missing_ok=False):
                        return self._real.unlink(missing_ok=missing_ok)

                srv.cache.slot_path = lambda slot: EnospcPath(real_slot_path(slot))
                try:
                    # 1. Serve complete video while every disk cache write hits ENOSPC.
                    conn = srv.connect(timeout=10)
                    try:
                        conn.request(
                            "GET",
                            "/magnet/drive/stream?path=diskfull.mkv",
                            headers=srv.auth_headers({"Range": "bytes=0-"}),
                        )
                        resp = conn.getresponse()
                        self.assertEqual(resp.status, 206)
                        first = resp.read(FIRST_CHUNK_BYTES)
                        self.assertEqual(first, video[:FIRST_CHUNK_BYTES])
                        release.set()
                        rest = resp.read()
                        self.assertEqual(first + rest, video)
                    finally:
                        release.set()
                        conn.close()

                    self.assertTrue(wait_for(lambda: not srv.cache.fetches, timeout=3.0))
                    # Failed blocks must not enter cache, no residue left on disk, all slots returned!
                    self.assertEqual(len(srv.cache.blocks), 0)
                    self.assertEqual(len(srv.cache.slots), srv.cache.slot_count)
                    self.assertEqual(list(cache_dir.iterdir()), [])

                    # 2. Once disk space recovers, subsequent reads cache normally!
                    inject_enospc["active"] = False
                    origin.clear_rules()
                    conn = srv.connect(timeout=10)
                    try:
                        conn.request(
                            "GET",
                            "/magnet/drive/stream?path=diskfull.mkv",
                            headers=srv.auth_headers({"Range": "bytes=0-"}),
                        )
                        resp = conn.getresponse()
                        self.assertEqual(resp.status, 206)
                        self.assertEqual(resp.read(), video)
                    finally:
                        conn.close()

                    file = srv.cache.fresh_file("diskfull.mkv")
                    self.assertTrue(
                        wait_for(lambda: ("diskfull.mkv", file, 0) in srv.cache.blocks, timeout=3.0)
                    )
                    self.assertEqual(len(srv.cache.slots) + len(srv.cache.blocks), srv.cache.slot_count)
                finally:
                    release.set()
                    srv.cache.slot_path = real_slot_path

    def test_cache_reuses_slots_and_never_exceeds_capacity(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cache = DriveStreamCache("http://127.0.0.1:8788", root, capacity=2 * BLOCK_SIZE)
            try:
                file = DriveFile(6 * BLOCK_SIZE, '"v1"', None)
                for index in range(6):
                    cache.put(("sample.mkv", file, index * BLOCK_SIZE), bytes(BLOCK_SIZE))
                self.assertEqual(sum(slot.stat().st_size for slot in root.iterdir()), 2 * BLOCK_SIZE)
                self.assertEqual([key[2] for key in cache.blocks], [4 * BLOCK_SIZE, 5 * BLOCK_SIZE])
            finally:
                cache.close()

    def test_small_capacity_eviction_with_partial_blocks_and_version_changes(self):
        v1 = hashlib.shake_256(b"cap-v1").digest(5 * BLOCK_SIZE + 1000)
        v2 = hashlib.shake_256(b"cap-v2").digest(5 * BLOCK_SIZE + 1000)
        capacity = 2 * BLOCK_SIZE

        with ControllableOrigin({"cap.mkv": v1}, etags={"cap.mkv": '"cap-v1"'}) as origin:
            with tempfile.TemporaryDirectory() as directory, DriveStreamServerFixture(
                origin, directory, capacity=capacity
            ) as srv:
                cache_dir = Path(directory) / "drive-stream-cache"

                # 1. Stream entire v1 file across 6 blocks (exceeding 2-slot capacity repeatedly).
                conn = srv.connect()
                conn.request("GET", "/magnet/drive/stream?path=cap.mkv", headers=srv.auth_headers())
                resp = conn.getresponse()
                self.assertEqual(resp.status, 200)
                self.assertEqual(resp.read(), v1)
                conn.close()
                self.assertLessEqual(sum(p.stat().st_size for p in cache_dir.iterdir()), capacity)
                self.assertLessEqual(len(srv.cache.blocks), 2)

                # 2. Unaligned partial seek must not consume or leak cache slots.
                conn = srv.connect()
                conn.request(
                    "GET",
                    "/magnet/drive/stream?path=cap.mkv",
                    headers=srv.auth_headers({"Range": f"bytes={BLOCK_SIZE + 50000}-"}),
                )
                resp = conn.getresponse()
                self.assertEqual(resp.status, 206)
                self.assertEqual(resp.read(), v1[BLOCK_SIZE + 50000:])
                conn.close()
                self.assertLessEqual(sum(p.stat().st_size for p in cache_dir.iterdir()), capacity)

                # 3. Version change to v2 reclaims v1 slots and keeps disk usage strictly within capacity.
                origin.set_file("cap.mkv", v2, etag='"cap-v2"')
                conn = srv.connect()
                conn.request("GET", "/magnet/drive/stream?path=cap.mkv", headers=srv.auth_headers())
                resp = conn.getresponse()
                self.assertEqual(resp.status, 200)
                self.assertEqual(resp.read(), v2)
                conn.close()

                self.assertTrue(wait_for(lambda: not srv.cache.fetches, timeout=3.0))
                self.assertLessEqual(sum(p.stat().st_size for p in cache_dir.iterdir()), capacity)
                self.assertEqual(len(srv.cache.slots) + len(srv.cache.blocks), 2)


if __name__ == "__main__":
    unittest.main()
