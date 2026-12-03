"""Loopback API and persistent qBittorrent-to-Drive worker."""

import argparse
import base64
import contextlib
import hashlib
import hmac
import http.client
import http.cookiejar
import json
import logging
import mimetypes
import os
import re
import secrets
import sqlite3
import subprocess
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path, PurePosixPath
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, quote, urlencode, urlsplit
from urllib.request import HTTPCookieProcessor, ProxyHandler, Request, build_opener

LOG = logging.getLogger("magnet-jobs")
QBT_URL = "http://127.0.0.1:8081"
COLLECTION = "/magnet/jobs"
PREVIEWS = "/magnet/previews"
RETRY_DELAYS = (5, 15, 60)
MAX_REQUEST_BYTES = 32_768
CLEANUP_RETRY_SECONDS = 60
RCLONE_SERVE_URL = "http://127.0.0.1:8788"
STREAM_CHUNK = 256 * 1024
STREAM_LEASE_SECONDS = 1800
STREAM_WAIT_SECONDS = 20
STREAM_MIN_PREFIX = 8 * 1024 * 1024
DRIVE_CACHE_SECONDS = 90
VIDEO_EXTENSIONS = {".mp4", ".m4v", ".mkv", ".webm", ".mov", ".avi", ".ts", ".flv", ".wmv", ".mpeg", ".mpg"}



class InvalidData(ValueError):
    """An invalid request or task that won't succeed if retried unchanged."""


class IntegrationError(RuntimeError):
    """A retryable error from qBittorrent or rclone."""


def magnet_hash(uri):
    if not isinstance(uri, str) or not uri.startswith("magnet:?"):
        raise InvalidData("magnet must be a magnet:? link")
    if any(ord(char) < 33 or ord(char) == 127 for char in uri):
        raise InvalidData("magnet contains whitespace or control characters")
    hashes = set()
    for topic in parse_qs(urlsplit(uri).query).get("xt", []):
        if not topic.lower().startswith("urn:btih:"):
            continue
        value = topic[9:]
        if re.fullmatch(r"[a-fA-F0-9]{40}", value):
            hashes.add(value.lower())
        elif re.fullmatch(r"[A-Z2-7]{32}", value, re.IGNORECASE | re.ASCII):
            hashes.add(base64.b32decode(value.upper()).hex())
        else:
            raise InvalidData("invalid BitTorrent v1 info hash")
    if len(hashes) != 1:
        raise InvalidData("magnet must contain one unique BitTorrent v1 info hash")
    return hashes.pop()


class Jobs:
    def __init__(self, path):
        self.path = path
        with self.connect() as db:
            db.execute("PRAGMA journal_mode=WAL")
            columns = [column["name"] for column in db.execute("PRAGMA table_info(jobs)")]
            if columns and "request_key" not in columns:
                db.execute("BEGIN IMMEDIATE")
                db.execute("ALTER TABLE jobs RENAME TO jobs_legacy")
            db.execute("""
                CREATE TABLE IF NOT EXISTS jobs (
                    id TEXT PRIMARY KEY,
                    info_hash TEXT NOT NULL,
                    request_key TEXT NOT NULL UNIQUE,
                    work_id TEXT NOT NULL,
                    magnet TEXT NOT NULL,
                    destination TEXT NOT NULL DEFAULT 'drive',
                    selection TEXT,
                    title TEXT,
                    state TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    download_started_at REAL,
                    downloaded_at REAL,
                    upload_started_at REAL,
                    completed_at REAL,
                    download_progress REAL NOT NULL DEFAULT 0,
                    downloaded_bytes INTEGER NOT NULL DEFAULT 0,
                    total_bytes INTEGER,
                    uploaded_files INTEGER NOT NULL DEFAULT 0,
                    upload_progress REAL NOT NULL DEFAULT 0,
                    uploaded_bytes INTEGER NOT NULL DEFAULT 0,
                    upload_speed INTEGER NOT NULL DEFAULT 0,
                    upload_eta INTEGER,
                    upload_stage TEXT,
                    upload_file_name TEXT,
                    stream_index INTEGER,
                    stream_requested_at REAL,
                    files TEXT NOT NULL DEFAULT '[]',
                    attempts INTEGER NOT NULL DEFAULT 0,
                    retry_at REAL NOT NULL DEFAULT 0,
                    error TEXT,
                    error_stage TEXT,
                    cleanup_after REAL
                )
            """)
            if columns and "request_key" not in columns:
                old = ", ".join(columns)
                db.execute(f"""
                    INSERT INTO jobs ({old}, request_key, work_id)
                    SELECT {old}, info_hash, id FROM jobs_legacy
                """)
                db.execute("DROP TABLE jobs_legacy")
            elif columns and "cleanup_after" not in columns:
                db.execute("ALTER TABLE jobs ADD COLUMN cleanup_after REAL")
            # 旧库平滑升级：上传遥测与边下边播标记都按列补齐。
            existing = {
                column["name"] for column in db.execute("PRAGMA table_info(jobs)")
            }
            for name, ddl in {
                "upload_progress": "REAL NOT NULL DEFAULT 0",
                "uploaded_bytes": "INTEGER NOT NULL DEFAULT 0",
                "upload_speed": "INTEGER NOT NULL DEFAULT 0",
                "upload_eta": "INTEGER",
                "upload_stage": "TEXT",
                "upload_file_name": "TEXT",
                "stream_index": "INTEGER",
                "stream_requested_at": "REAL",
            }.items():
                if name not in existing:
                    db.execute(f"ALTER TABLE jobs ADD COLUMN {name} {ddl}")
            db.execute("""
                CREATE TABLE IF NOT EXISTS previews (
                    id TEXT PRIMARY KEY,
                    info_hash TEXT NOT NULL UNIQUE,
                    magnet TEXT NOT NULL,
                    state TEXT NOT NULL,
                    started_at REAL NOT NULL,
                    title TEXT,
                    files TEXT NOT NULL DEFAULT '[]',
                    error TEXT
                )
            """)

    @contextlib.contextmanager
    def connect(self):
        with contextlib.closing(sqlite3.connect(self.path, timeout=10)) as db:
            db.row_factory = sqlite3.Row
            with db:
                yield db

    def submit(self, magnet=None, preview_id=None, selection=None, destination="drive"):
        if destination not in ("drive", "phone"):
            raise InvalidData("invalid destination")
        now = time.time()
        with self.connect() as db:
            db.execute("BEGIN IMMEDIATE")
            title = None
            if preview_id is not None:
                if not isinstance(preview_id, str):
                    raise InvalidData("invalid preview ID")
                preview = db.execute("SELECT * FROM previews WHERE id=?", (preview_id,)).fetchone()
                if preview is None or preview["state"] != "ready":
                    raise InvalidData("preview is not ready")
                valid_indexes = {file["index"] for file in json.loads(preview["files"])}
                if not isinstance(selection, list) or not selection or any(
                    type(index) is not int or index not in valid_indexes for index in selection
                ):
                    raise InvalidData("select at least one valid file")
                selection = sorted(set(selection))
                magnet = preview["magnet"]
                info_hash = preview["info_hash"]
                work_id = preview["id"]
                title = preview["title"]
                request_key = f"{info_hash}:{destination}:{','.join(map(str, selection))}"
            else:
                info_hash = magnet_hash(magnet)
                if selection is not None or destination != "drive":
                    raise InvalidData("file selection or phone downloads require a preview")
                work_id = self.resource_id(db, info_hash)
                request_key = info_hash
            db.execute("""
                INSERT INTO jobs (id, info_hash, request_key, work_id, magnet, destination,
                                  selection, title, state, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?, ?)
                ON CONFLICT (request_key) DO NOTHING
            """, (uuid.uuid4().hex, info_hash, request_key, work_id, magnet, destination,
                  json.dumps(selection) if selection is not None else None, title, now, now))
            db.execute("""
                UPDATE jobs
                SET state=error_stage, attempts=0, retry_at=0, error=NULL,
                    error_stage=NULL, updated_at=?
                WHERE request_key=? AND state='failed' AND attempts > ?
            """, (now, request_key, len(RETRY_DELAYS)))
            return db.execute("SELECT * FROM jobs WHERE request_key=?", (request_key,)).fetchone()

    @staticmethod
    def resource_id(db, info_hash):
        preview = db.execute("SELECT id FROM previews WHERE info_hash=?", (info_hash,)).fetchone()
        if preview:
            return preview["id"]
        job = db.execute("SELECT work_id FROM jobs WHERE info_hash=? ORDER BY created_at LIMIT 1",
                         (info_hash,)).fetchone()
        return job["work_id"] if job else uuid.uuid4().hex

    def preview(self, magnet):
        info_hash = magnet_hash(magnet)
        with self.connect() as db:
            db.execute("BEGIN IMMEDIATE")
            work_id = self.resource_id(db, info_hash)
            db.execute("""
                INSERT INTO previews (id, info_hash, magnet, state, started_at)
                VALUES (?, ?, ?, 'resolving', ?)
                ON CONFLICT (info_hash) DO UPDATE SET state='resolving',
                    magnet=excluded.magnet, started_at=excluded.started_at, error=NULL
                WHERE previews.state='failed'
            """, (work_id, info_hash, magnet, time.time()))
            return db.execute("SELECT * FROM previews WHERE info_hash=?", (info_hash,)).fetchone()

    def get_preview(self, preview_id):
        with self.connect() as db:
            return db.execute("SELECT * FROM previews WHERE id=?", (preview_id,)).fetchone()

    def pending_previews(self):
        with self.connect() as db:
            return db.execute("SELECT * FROM previews WHERE state='resolving'").fetchall()

    def finish_preview(self, preview, state, title=None, files=(), error=None):
        with self.connect() as db:
            db.execute(
                "UPDATE previews SET state=?, title=?, files=?, error=? WHERE id=?",
                (state, title, json.dumps(files), error, preview["id"]),
            )

    def list(self):
        with self.connect() as db:
            return db.execute("SELECT * FROM jobs ORDER BY created_at DESC LIMIT 100").fetchall()

    def titles(self):
        with self.connect() as db:
            return {
                row["work_id"]: row["title"]
                for row in db.execute(
                    "SELECT work_id, title FROM jobs WHERE title IS NOT NULL"
                )
            }

    def active_upload_count(self):
        with self.connect() as db:
            row = db.execute(
                "SELECT COUNT(*) AS total FROM jobs WHERE state='uploading'"
            ).fetchone()
            return int(row["total"]) if row else 0

    def other_downloading(self, job):
        with self.connect() as db:
            return db.execute("""
                SELECT 1 FROM jobs
                WHERE info_hash=? AND id<>? AND state='downloading' LIMIT 1
            """, (job["info_hash"], job["id"])).fetchone() is not None

    def get(self, job_id):
        with self.connect() as db:
            return db.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()

    def pending(self):
        with self.connect() as db:
            return db.execute("""
                SELECT * FROM jobs
                WHERE state IN ('queued', 'downloading', 'uploading') AND retry_at <= ?
                ORDER BY created_at
            """, (time.time(),)).fetchall()

    def pending_cleanup(self):
        with self.connect() as db:
            return db.execute("""
                SELECT job.* FROM jobs AS job
                WHERE job.destination='drive' AND job.state='completed' AND job.cleanup_after <= ?
                  AND NOT EXISTS (
                      SELECT 1 FROM jobs AS other
                      WHERE other.work_id=job.work_id
                        AND (other.destination='phone' OR other.state<>'completed')
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM previews
                      WHERE previews.id=job.work_id AND previews.state='resolving'
                  )
                ORDER BY job.completed_at
            """, (time.time(),)).fetchall()

    def update(self, job_id, **fields):
        fields["updated_at"] = time.time()
        assignments = ", ".join(f"{name}=?" for name in fields)
        with self.connect() as db:
            db.execute(f"UPDATE jobs SET {assignments} WHERE id=?",
                       (*fields.values(), job_id))

    def advance(self, job, **fields):
        self.update(job["id"], attempts=0, retry_at=0, error=None, error_stage=None, **fields)

    def failure(self, job, error, retry):
        attempts = job["attempts"] + 1
        fields = {"attempts": attempts, "error": str(error),
                  "error_stage": job["state"], "retry_at": 0}
        if retry and attempts <= len(RETRY_DELAYS):
            fields["retry_at"] = time.time() + RETRY_DELAYS[attempts - 1]
        else:
            fields["state"] = "failed"
        self.update(job["id"], **fields)
        LOG.warning("job %s in %s: %s", job["id"], job["state"], error)


class QBittorrent:
    def __init__(self, password):
        self.password = password
        self.opener = build_opener(ProxyHandler({}), HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def request(self, endpoint, data=None, content_type=None):
        headers = {"Referer": QBT_URL + "/"}
        if content_type:
            headers["Content-Type"] = content_type
        request = Request(QBT_URL + "/api/v2/" + endpoint, data=data, headers=headers)
        with self.opener.open(request, timeout=10) as response:
            return response.read().decode("utf-8")

    def call(self, endpoint, data=None, content_type=None):
        try:
            try:
                return self.request(endpoint, data, content_type)
            except HTTPError as error:
                if error.code not in (401, 403):
                    raise
                error.close()
                credentials = urlencode({"username": "admin", "password": self.password}).encode()
                if self.request("auth/login", credentials).strip() != "Ok.":
                    raise IntegrationError("qBittorrent rejected the Web UI credentials")
                return self.request(endpoint, data, content_type)
        except (URLError, TimeoutError, OSError) as error:
            raise IntegrationError(f"qBittorrent {endpoint.split('?')[0]}: {error}") from error

    def torrent(self, info_hash):
        result = json.loads(self.call("torrents/info?" + urlencode({"hashes": info_hash})))
        return result[0] if result else None

    def add(self, magnet, directory, metadata_only=False):
        boundary = secrets.token_hex(24)
        fields = {"urls": magnet, "savepath": str(directory), "autoTMM": "false"}
        if metadata_only:
            fields["stopCondition"] = "MetadataReceived"
        body = "".join(
            f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"\r\n\r\n{value}\r\n'
            for key, value in fields.items()
        ) + f"--{boundary}--\r\n"
        if self.call("torrents/add", body.encode(),
                     f"multipart/form-data; boundary={boundary}").strip() != "Ok.":
            raise IntegrationError("qBittorrent did not accept the magnet")

    def files(self, info_hash):
        return json.loads(self.call("torrents/files?" + urlencode({"hash": info_hash})))

    def pause(self, info_hash):
        self.call("torrents/pause", urlencode({"hashes": info_hash}).encode())

    def remove(self, info_hash):
        self.call("torrents/delete", urlencode({"hashes": info_hash, "deleteFiles": "false"}).encode())

    def resume(self, info_hash):
        self.call("torrents/resume", urlencode({"hashes": info_hash}).encode())

    def set_priority(self, info_hash, indexes, priority):
        if indexes:
            self.call("torrents/filePrio", urlencode({
                "hash": info_hash, "id": "|".join(map(str, indexes)), "priority": priority,
            }).encode())

    def properties(self, info_hash):
        return json.loads(self.call(
            "torrents/properties?" + urlencode({"hash": info_hash})
        ))

    def piece_states(self, info_hash):
        return json.loads(self.call(
            "torrents/pieceStates?" + urlencode({"hash": info_hash})
        ))

    def enable_sequential(self, info_hash):
        torrent = self.torrent(info_hash)
        if torrent is None:
            raise IntegrationError("torrent is not in qBittorrent")
        body = urlencode({"hashes": info_hash}).encode()
        if not torrent.get("seq_dl"):
            self.call("torrents/toggleSequentialDownload", body)
        if not torrent.get("f_l_piece_prio"):
            self.call("torrents/toggleFirstLastPiecePrio", body)


def local_file(directory, name, size, *, missing_ok=False):
    if not isinstance(name, str) or not name or "\\" in name:
        raise InvalidData("invalid torrent file path")
    relative = PurePosixPath(name)
    if relative.is_absolute() or not relative.parts or ".." in relative.parts:
        raise InvalidData("torrent file path escapes the job directory")
    candidate = directory / relative
    if candidate.resolve() != candidate:
        raise InvalidData("downloaded file has an unsafe path")
    if missing_ok and not candidate.exists():
        return candidate
    if not candidate.is_file():
        raise InvalidData("downloaded file is missing or has an unsafe path")
    if candidate.stat().st_size != size:
        raise InvalidData("downloaded file size differs from the torrent manifest")
    return candidate


def safe_relative(path, allow_empty=True):
    """Normalize a cloud-library relative path and reject traversal."""
    if not isinstance(path, str) or "\\" in path:
        raise InvalidData("invalid cloud library path")
    pure = PurePosixPath(path)
    if pure.is_absolute() or ".." in pure.parts:
        raise InvalidData("cloud library path escapes its root")
    value = "/".join(part for part in pure.parts if part not in ("", "."))
    if not value and not allow_empty:
        raise InvalidData("cloud library path is required")
    return value


def video_content_type(name):
    suffix = PurePosixPath(name).suffix.lower()
    return {
        ".mkv": "video/x-matroska",
        ".mp4": "video/mp4",
        ".m4v": "video/mp4",
        ".webm": "video/webm",
        ".ts": "video/mp2t",
        ".mov": "video/quicktime",
        ".avi": "video/x-msvideo",
    }.get(suffix, mimetypes.guess_type(name)[0] or "application/octet-stream")


def is_video(name):
    return PurePosixPath(name).suffix.lower() in VIDEO_EXTENSIONS


def stream_path(directory, name):
    """Path check for in-progress files (size may still be sparse)."""
    if not isinstance(name, str) or not name or "\\" in name:
        raise InvalidData("invalid torrent file path")
    relative = PurePosixPath(name)
    if relative.is_absolute() or not relative.parts or ".." in relative.parts:
        raise InvalidData("torrent file path escapes the job directory")
    candidate = directory / relative
    if candidate.resolve() != candidate or not candidate.is_file():
        raise InvalidData("downloaded file is missing or has an unsafe path")
    return candidate


def piece_layout(files, index, piece_size, piece_count):
    offset = 0
    target = None
    for position, file in enumerate(files):
        file_index = file.get("index", position)
        if file_index == index:
            target = file
            break
        offset += int(file.get("size") or 0)
    if target is None or piece_size <= 0:
        raise InvalidData("file is not part of the torrent")
    size = int(target.get("size") or 0)
    first = offset // piece_size
    last = min((offset + size - 1) // piece_size, max(0, piece_count - 1)) if size else first
    return offset, size, first, last


def ready_prefix_bytes(states, first_piece, size, piece_size):
    count = 0
    for state in states[first_piece:]:
        if int(state) != 2:
            break
        count += 1
    return min(count * piece_size, size)


def tail_ready(states, last_piece, first_piece):
    if not states:
        return False
    last = min(last_piece, len(states) - 1)
    if int(states[last]) != 2:
        return False
    if last > first_piece and int(states[last - 1]) != 2:
        return False
    return True


def pieces_ready(states, first_piece, last_piece):
    return all(
        int(state) == 2
        for state in states[first_piece:last_piece + 1]
    )


class Drive:
    def __init__(self, prefix, library=None, serve_url=RCLONE_SERVE_URL):
        self.prefix = prefix.rstrip("/")
        self.library = (library or prefix).rstrip("/")
        self.serve_url = serve_url.rstrip("/")

    @staticmethod
    def run(*args):
        try:
            result = subprocess.run(
                ["rclone", *args, "--contimeout", "15s", "--timeout", "2m"],
                stdin=subprocess.DEVNULL, capture_output=True, text=True,
                encoding="utf-8", errors="replace",
            )
        except OSError as error:
            raise IntegrationError("could not run rclone") from error
        if result.returncode:
            detail = (result.stderr.strip().splitlines() or ["no diagnostic"])[-1]
            raise IntegrationError(f"rclone {args[0]} failed: {detail[:360]}")
        return result.stdout

    def remote_root(self):
        return self.prefix.split(":", 1)[0] + ":"

    def about(self):
        raw = json.loads(self.run("about", self.remote_root(), "--json"))

        def number(name):
            value = raw.get(name)
            return int(value) if isinstance(value, (int, float)) else None

        return {
            "total_bytes": number("total"),
            "used_bytes": number("used"),
            "free_bytes": number("free"),
            "trashed_bytes": number("trashed"),
        }

    def lsjson(self, path=None, recursive=False, dirs_only=False):
        target = path or self.library
        args = ["lsjson", target]
        if recursive:
            args.append("--recursive")
            args.append("--fast-list")
        if dirs_only:
            args.append("--dirs-only")
        else:
            args.append("--files-only")
        return json.loads(self.run(*args))

    @staticmethod
    def _eta(remaining, speed):
        if speed <= 0 or remaining <= 0:
            return None
        return max(0, int(remaining / speed))

    def upload(self, path, job_id, file, on_progress=None):
        """Hash locally then upload with rclone, reporting real-time byte stats."""
        destination = f"{self.prefix}/{job_id}/{file['name']}"
        size = int(file["size"])
        digest = hashlib.md5()
        hashed = 0
        started = time.monotonic()
        with path.open("rb") as stream:
            while True:
                block = stream.read(4 * 1024 * 1024)
                if not block:
                    break
                digest.update(block)
                hashed += len(block)
                if on_progress:
                    elapsed = max(time.monotonic() - started, 0.001)
                    speed = int(hashed / elapsed)
                    on_progress("hashing", hashed, speed, self._eta(size - hashed, speed))
        checksum = digest.hexdigest()

        command = [
            "rclone", "copyto", str(path), destination,
            "--checksum", "--drive-chunk-size", "64M",
            "--use-json-log", "--stats", "2s", "--stats-log-level", "NOTICE",
            "--contimeout", "15s", "--timeout", "2m",
        ]
        try:
            process = subprocess.Popen(
                command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, text=True, encoding="utf-8",
                errors="replace",
            )
        except OSError as error:
            raise IntegrationError("could not run rclone") from error
        tail = []
        last_report = 0.0
        code = None
        try:
            assert process.stderr is not None
            for line in process.stderr:
                tail.append(line.rstrip())
                tail = tail[-20:]
                if not on_progress:
                    continue
                try:
                    payload = json.loads(line)
                except ValueError:
                    continue
                stats = payload.get("stats") if isinstance(payload, dict) else None
                if not isinstance(stats, dict):
                    continue
                now = time.monotonic()
                if now - last_report < 1.5:
                    continue
                last_report = now
                current = min(int(stats.get("bytes") or 0), size)
                speed = int(stats.get("speed") or 0)
                eta = stats.get("eta")
                on_progress(
                    "uploading", current, max(0, speed),
                    int(eta) if isinstance(eta, (int, float)) else self._eta(size - current, speed),
                )
            code = process.wait()
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)
        if code != 0:
            detail = (tail or ["no diagnostic"])[-1]
            raise IntegrationError(f"rclone copyto failed: {detail[:360]}")

        if on_progress:
            on_progress("verifying", size, 0, None)
        remote = json.loads(self.run("lsjson", "--stat", "--hash", destination))
        hashes = {
            name.lower(): value
            for name, value in (remote.get("Hashes") or {}).items()
        }
        if remote.get("Size") != size or (hashes.get("md5") or "").lower() != checksum:
            raise IntegrationError("Drive verification failed: size or MD5 differs")
        return {
            **file, "drive_path": destination, "drive_id": remote.get("ID"),
            "md5": checksum, "progress": 1.0,
        }


class Worker:
    def __init__(self, jobs, qbt, drive, downloads):
        self.jobs = jobs
        self.qbt = qbt
        self.drive = drive
        self.downloads = downloads
        self._upload_lock = threading.Lock()
        self._upload_thread = None
        self._leases = {}
        self._drive_about_cache = (0.0, None)
        self._drive_items_cache = {}

    # ---------------------------------------------------------------- preview
    def resolve_preview(self, preview):
        if time.time() - preview["started_at"] > 120:
            raise InvalidData("磁力解析超时，稍后可重试")
        directory = self.downloads / preview["id"]
        directory.mkdir(exist_ok=True)
        if directory.resolve() != directory:
            raise InvalidData("unsafe job directory")
        info_hash = preview["info_hash"]
        torrent = self.qbt.torrent(info_hash)
        if torrent is None:
            self.qbt.add(preview["magnet"], directory, metadata_only=True)
            return
        if Path(torrent["save_path"]).resolve() != directory:
            raise InvalidData("torrent belongs to a different download directory")
        if torrent["state"] in {"error", "missingFiles"}:
            raise InvalidData(f"qBittorrent reported {torrent['state']}")
        files = self.qbt.files(info_hash)
        if files:
            manifest = [
                {"index": file.get("index", index), "name": file["name"], "size": file["size"]}
                for index, file in enumerate(files)
            ]
            self.jobs.finish_preview(preview, "ready", torrent.get("name") or info_hash, manifest)

    # ------------------------------------------------------------ stream lease
    def lease_stream(self, work_id):
        self._leases[work_id] = time.time() + STREAM_LEASE_SECONDS

    def stream_leased(self, work_id):
        expiry = self._leases.get(work_id)
        if expiry is None:
            return False
        if expiry <= time.time():
            self._leases.pop(work_id, None)
            return False
        return True

    def piece_snapshot(self, job):
        index = job["stream_index"]
        if index is None:
            return None
        try:
            properties = self.qbt.properties(job["info_hash"])
            piece_size = int(properties.get("piece_size") or 0)
            states = [int(state) for state in self.qbt.piece_states(job["info_hash"])]
            if piece_size <= 0 or not states:
                return None
            files = self.qbt.files(job["info_hash"])
            _, size, first, last = piece_layout(files, index, piece_size, len(states))
            return {
                "states": states, "piece_size": piece_size,
                "size": size, "first": first, "last": last,
            }
        except (IntegrationError, InvalidData, ValueError, KeyError, TypeError):
            return None

    def job_streaming(self, job):
        index = job["stream_index"]
        if index is None:
            return None
        snapshot = self.piece_snapshot(job)
        if snapshot is None:
            return None
        states = snapshot["states"]
        piece_size = snapshot["piece_size"]
        size = snapshot["size"]
        prefix = ready_prefix_bytes(states, snapshot["first"], size, piece_size)
        streamable = (
            prefix >= min(STREAM_MIN_PREFIX, size)
            and tail_ready(states, snapshot["last"], snapshot["first"])
        )
        return {
            "index": index,
            "streamable": streamable,
            "ready_ratio": round(prefix / size, 4) if size else 0.0,
            "ready_bytes": prefix,
            "piece_size": piece_size,
        }

    def prepare_stream(self, job, index):
        if job["state"] not in ("queued", "downloading"):
            raise InvalidData("边下边播仅适用于下载中的任务")
        files = json.loads(job["files"])
        indexes = [int(file["index"]) for file in files]
        if index not in indexes:
            raise InvalidData("file is not part of this job")
        # 顺序下载 + 首尾分片优先，并把当前观看文件提到最高优先级。
        self.qbt.enable_sequential(job["info_hash"])
        try:
            self.qbt.set_priority(job["info_hash"], [item for item in indexes if item != index], 1)
            self.qbt.set_priority(job["info_hash"], [index], 7)
        except (IntegrationError, ValueError):
            # 已下载完成的文件可能不允许再改优先级，不影响播放。
            pass
        self.jobs.update(job["id"], stream_index=index, stream_requested_at=time.time())
        return self.job_streaming(self.jobs.get(job["id"]))

    # ----------------------------------------------------------------- upload
    def _invalidate_drive_cache(self):
        self._drive_about_cache = (0.0, None)
        self._drive_items_cache.clear()

    def start_upload(self, job, directory):
        with self._upload_lock:
            if self._upload_thread is not None and self._upload_thread.is_alive():
                return False
            self._upload_thread = threading.Thread(
                target=self._run_upload,
                args=(job, directory),
                name=f"upload-{job['id'][:8]}",
                daemon=True,
            )
            self._upload_thread.start()
            return True

    def _run_upload(self, job, directory):
        try:
            self.upload(job, directory)
            self.release_completed()
        except InvalidData as error:
            self.jobs.failure(self.jobs.get(job["id"]), error, retry=False)
        except (IntegrationError, OSError, ValueError, KeyError) as error:
            self.jobs.failure(self.jobs.get(job["id"]), error, retry=True)

    # -------------------------------------------------------------- main step
    def step(self, job):
        directory = self.downloads / job["work_id"]
        if job["state"] == "uploading":
            self.start_upload(job, directory)
            self.release_completed()
            return
        if job["state"] == "queued" and self.jobs.other_downloading(job):
            return
        directory.mkdir(exist_ok=True)
        if directory.resolve() != directory:
            raise InvalidData("unsafe job directory")
        info_hash = job["info_hash"]
        selection = json.loads(job["selection"]) if job["selection"] is not None else None
        torrent = self.qbt.torrent(info_hash)
        if torrent is None:
            self.qbt.add(job["magnet"], directory, metadata_only=selection is not None)
            if job["state"] != "queued":
                self.jobs.advance(job, state="queued")
            LOG.info("job %s submitted to qBittorrent", job["id"])
            return
        if Path(torrent["save_path"]).resolve() != directory:
            raise InvalidData("torrent belongs to a different download directory")
        state = torrent["state"]
        if state in {"error", "missingFiles"}:
            raise InvalidData(f"qBittorrent reported {state}")
        files = self.qbt.files(info_hash)
        if not files:
            return
        indexed = {file.get("index", index): file for index, file in enumerate(files)}
        indexes = set(indexed) if selection is None else set(selection)
        if any(index not in indexed for index in indexes):
            raise InvalidData("torrent file indexes differ from its preview")
        selected = [indexed[index] for index in sorted(indexes)]
        complete = all(file["progress"] >= 1 for file in selected)
        if job["state"] == "queued" and not complete:
            self.qbt.pause(info_hash)
            self.qbt.set_priority(info_hash, [
                idx for idx, file in indexed.items() if idx not in indexes
                and file["progress"] < 1 and file["priority"] != 0
            ], 0)
            self.qbt.set_priority(info_hash, [idx for idx in indexes if indexed[idx]["priority"] == 0], 1)
            self.qbt.resume(info_hash)
        total = sum(file["size"] for file in selected)
        downloaded = sum(int(file["size"] * file["progress"]) for file in selected)
        title = torrent.get("name") or job["title"] or info_hash
        manifest = [
            {
                "index": index,
                "name": indexed[index]["name"],
                "size": indexed[index]["size"],
                "progress": round(min(1.0, float(indexed[index]["progress"])), 4),
            }
            for index in sorted(indexes)
        ]
        if complete and not state.startswith("checking"):
            for file in manifest:
                local_file(directory, file["name"], file["size"])
            self.qbt.pause(info_hash)
            now = time.time()
            fields = ({"state": "completed", "completed_at": now} if job["destination"] == "phone"
                      else {"state": "uploading", "upload_started_at": now})
            self.jobs.advance(
                job, downloaded_at=now, download_progress=1, downloaded_bytes=total,
                total_bytes=total, files=json.dumps(manifest), title=title,
                upload_progress=0, uploaded_bytes=0, upload_speed=0,
                upload_eta=None, upload_stage=None, upload_file_name=None,
                **fields,
            )
            LOG.info("job %s download complete", job["id"])
            return
        self.jobs.advance(
            job, state="downloading",
            download_progress=downloaded / total if total else 0,
            downloaded_bytes=downloaded, total_bytes=total, title=title,
            files=json.dumps(manifest),
            download_started_at=job["download_started_at"] or time.time(),
        )

    def upload(self, job, directory):
        files = json.loads(job["files"])
        total = sum(int(file["size"]) for file in files) or 1
        prior = sum(int(file["size"]) for file in files[: job["uploaded_files"]])
        for index in range(job["uploaded_files"], len(files)):
            file = files[index]
            path = local_file(directory, file["name"], file["size"])
            state = {"last": 0.0}

            def report(stage, current, speed, eta, file=file, state=state, prior=prior):
                now = time.monotonic()
                if stage != "verifying" and now - state["last"] < 1.5:
                    return
                state["last"] = now
                uploaded = prior + min(int(current), int(file["size"]))
                self.jobs.update(
                    job["id"],
                    upload_stage=stage,
                    upload_file_name=file["name"],
                    uploaded_bytes=uploaded,
                    upload_progress=min(1.0, uploaded / total),
                    upload_speed=max(0, int(speed or 0)),
                    upload_eta=eta,
                )

            files[index] = self.drive.upload(path, job["id"], file, report)
            prior += int(file["size"])
            self.jobs.advance(
                job, files=json.dumps(files), uploaded_files=index + 1,
                uploaded_bytes=prior, upload_progress=min(1.0, prior / total),
            )
            job = self.jobs.get(job["id"])
        now = time.time()
        self.jobs.advance(
            job, state="completed", completed_at=now, cleanup_after=now,
            upload_progress=1, uploaded_bytes=total, upload_speed=0,
            upload_eta=None, upload_stage=None, upload_file_name=None,
        )
        self._invalidate_drive_cache()
        LOG.info("job %s completed with Drive verification", job["id"])

    def cleanup(self, job):
        files = json.loads(job["files"])
        if not files or len(files) != job["uploaded_files"] or any(
            not file.get("drive_path") or not file.get("md5") for file in files
        ):
            raise InvalidData("local cleanup requires verified Drive files")
        if not re.fullmatch(r"[a-f0-9]{32}", job["work_id"]):
            raise InvalidData("invalid download directory ID")
        directory = self.downloads / job["work_id"]
        if directory.resolve() != directory:
            raise InvalidData("unsafe job directory")
        paths = [local_file(directory, file["name"], file["size"], missing_ok=True) for file in files]
        # Detach the torrent before unlinking its verified files. A newly queued
        # job can restore the torrent from its magnet when the worker picks it up.
        info_hash = job["info_hash"]
        torrent = self.qbt.torrent(info_hash)
        if torrent is not None:
            if Path(torrent["save_path"]).resolve() != directory:
                raise InvalidData("torrent belongs to a different download directory")
            self.qbt.remove(info_hash)
            if self.qbt.torrent(info_hash) is not None:
                raise IntegrationError("waiting for qBittorrent to detach the torrent")
        for path in paths:
            path.unlink(missing_ok=True)
        self.jobs.update(job["id"], cleanup_after=None)
        LOG.info("job %s released verified local files", job["id"])

    def release_completed(self):
        for job in self.jobs.pending_cleanup():
            if self.stream_leased(job["work_id"]):
                # 有人正在串流 VPS 本地副本，续租后再删。
                self.jobs.update(
                    job["id"],
                    cleanup_after=time.time() + CLEANUP_RETRY_SECONDS,
                )
                continue
            try:
                self.cleanup(job)
            except InvalidData as error:
                self.jobs.update(job["id"], cleanup_after=None)
                LOG.warning("job %s kept local files: %s", job["id"], error)
            except (IntegrationError, OSError, ValueError, KeyError) as error:
                self.jobs.update(job["id"], cleanup_after=time.time() + CLEANUP_RETRY_SECONDS)
                LOG.warning("job %s local cleanup will retry: %s", job["id"], error)

    # ------------------------------------------------------------- drive cloud
    def drive_about(self, force=False):
        now = time.time()
        cached_at, cached = self._drive_about_cache
        if not force and cached is not None and now - cached_at < DRIVE_CACHE_SECONDS:
            return {**cached, "stale": False}
        try:
            about = self.drive.about()
            stats = self._drive_items_cache.get(("all", ""))
            library_videos = 0
            library_bytes = 0
            if stats is not None:
                items = stats[1].get("items") or []
                library_videos = len(items)
                library_bytes = sum(int(item.get("size") or 0) for item in items)
            result = {
                "connected": True,
                "provider": "Google Drive",
                **about,
                "active_uploads": self.jobs.active_upload_count(),
                "library_videos": library_videos,
                "library_bytes": library_bytes,
                "stale": False,
                "updated_at": int(now),
            }
            self._drive_about_cache = (now, result)
            return result
        except IntegrationError as error:
            if cached is not None:
                return {**cached, "stale": True, "error": str(error)}
            return {
                "connected": False,
                "provider": "Google Drive",
                "active_uploads": self.jobs.active_upload_count(),
                "error": str(error),
                "stale": False,
                "updated_at": int(now),
            }

    @staticmethod
    def _cloud_item(entry, base, titles):
        relative = "/".join(
            part for part in (base, entry.get("Path") or entry.get("Name") or "")
            if part
        )
        if not relative or not is_video(relative):
            return None
        parts = relative.split("/")
        job_dir = len(parts) > 1 and bool(
            re.fullmatch(r"[a-f0-9]{32}", parts[0])
        )
        job_id = parts[0] if job_dir else None
        return {
            "id": entry.get("ID") or relative,
            "name": entry.get("Name") or parts[-1],
            "path": relative,
            "stream_path": relative,
            "folder_label": "磁力离线" if job_id else (parts[0] if len(parts) > 1 else "云库"),
            "size": int(entry.get("Size") or 0),
            "mod_time": entry.get("ModTime") or "",
            "job_id": job_id,
        }

    def drive_items(self, view="recent", path="", force=False):
        if view not in ("recent", "folders", "all"):
            raise InvalidData("invalid cloud library view")
        key = (view, path)
        now = time.time()
        cached = self._drive_items_cache.get(key)
        if not force and cached is not None and now - cached[0] < DRIVE_CACHE_SECONDS:
            return cached[1]
        titles = self.jobs.titles()
        root = self.drive.library

        if view != "folders":
            entries = self.drive.lsjson(root, recursive=True)
            items = [
                item for item in (
                    self._cloud_item(entry, "", titles) for entry in entries
                ) if item is not None
            ]
            items.sort(key=lambda item: str(item.get("mod_time") or ""), reverse=True)
            result = {"view": "all", "path": "", "items": items, "folders": []}
            self._drive_items_cache[key] = (now, result)
            return result

        relative = safe_relative(path)
        if relative == "@jobs":
            entries = self.drive.lsjson(root, recursive=True)
            items = [
                item for item in (
                    self._cloud_item(entry, "", titles) for entry in entries
                ) if item is not None and item.get("job_id")
            ]
            items.sort(key=lambda item: str(item.get("mod_time") or ""), reverse=True)
            result = {
                "view": "folders", "path": relative, "items": items,
                "folders": [], "folder_label": "磁力离线",
            }
            self._drive_items_cache[key] = (now, result)
            return result

        target = f"{root}/{relative}" if relative else root
        dirs = self.drive.lsjson(target, recursive=False, dirs_only=True)
        files = self.drive.lsjson(target, recursive=False, dirs_only=False)
        items = [
            item for item in (
                self._cloud_item(entry, relative, titles) for entry in files
            ) if item is not None
        ]
        folders = []
        jobs_entries = []
        aggregate = {}
        if dirs:
            deep = self.drive.lsjson(target, recursive=True)
            for entry in deep:
                entry_path = entry.get("Path") or ""
                child = entry_path.split("/")[0]
                if re.fullmatch(r"[a-f0-9]{32}", child) or child in titles:
                    jobs_entries.append(entry)
                    continue
                bucket = aggregate.setdefault(child, [0, 0])
                bucket[0] += 1
                bucket[1] += int(entry.get("Size") or 0)
        for entry in dirs:
            name = entry.get("Name") or ""
            if not name or re.fullmatch(r"[a-f0-9]{32}", name) or name in titles:
                continue
            count, size = aggregate.get(name, [0, 0])
            folders.append({
                "name": name,
                "path": "/".join(part for part in (relative, name) if part),
                "count": count,
                "size": size,
            })
        if jobs_entries:
            folders.insert(0, {
                "name": "磁力离线",
                "path": "@jobs",
                "count": len(jobs_entries),
                "size": sum(int(entry.get("Size") or 0) for entry in jobs_entries),
            })
        result = {
            "view": "folders", "path": relative,
            "items": items, "folders": folders,
        }
        self._drive_items_cache[key] = (now, result)
        return result

    # ------------------------------------------------------------------- loop
    def run(self):
        while True:
            try:
                self.release_completed()
                for preview in self.jobs.pending_previews():
                    try:
                        self.resolve_preview(preview)
                    except (InvalidData, IntegrationError, OSError, ValueError, KeyError) as error:
                        self.jobs.finish_preview(preview, "failed", error=str(error))
                for job in self.jobs.pending():
                    try:
                        self.step(job)
                    except InvalidData as error:
                        self.jobs.failure(self.jobs.get(job["id"]), error, retry=False)
                    except (IntegrationError, OSError, ValueError, KeyError) as error:
                        self.jobs.failure(self.jobs.get(job["id"]), error, retry=True)
            except sqlite3.Error:
                LOG.exception("could not update job database")
            time.sleep(2)


def public_job(row):
    result = dict(row)
    for field in ("magnet", "request_key", "selection", "work_id", "cleanup_after"):
        result.pop(field)
    result["files"] = json.loads(result["files"])
    return result


def public_preview(row):
    return {key: (json.loads(row[key]) if key == "files" else row[key])
            for key in ("id", "state", "title", "files", "error")}


def parse_range(header, size):
    if not header:
        return 0, max(size - 1, 0), False
    match = re.fullmatch(r"bytes=(\d{0,19})-(\d{0,19})", header.strip())
    if match is None or not (match[1] or match[2]) or size <= 0:
        return None
    if match[1]:
        start = int(match[1])
        end = int(match[2]) if match[2] else size - 1
    else:
        start = max(0, size - int(match[2]))
        end = size - 1
    end = min(end, size - 1)
    if start > end or start >= size:
        return None
    return start, end, True


def handler_for(worker, secret):
    jobs = worker.jobs
    downloads = worker.downloads

    class API(BaseHTTPRequestHandler):
        def setup(self):
            self.request.settimeout(15)
            super().setup()

        def send_json(self, status, result):
            body = json.dumps(result, ensure_ascii=False).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def authorized(self):
            if hmac.compare_digest(self.headers.get("Authorization", "").encode(), secret):
                return True
            self.send_json(401, {"error": "Bearer token required"})
            return False

        def do_POST(self):
            path = urlsplit(self.path).path
            if not self.authorized():
                return
            prepare = re.fullmatch(
                COLLECTION + r"/([a-f0-9]{32})/files/(\d{1,8})/prepare-stream", path
            )
            if prepare:
                job = jobs.get(prepare.group(1))
                if job is None:
                    self.send_json(404, {"error": "job not found"})
                    return
                try:
                    streaming = worker.prepare_stream(job, int(prepare.group(2)))
                except (InvalidData, IntegrationError, ValueError) as error:
                    self.send_json(400, {"error": str(error)})
                    return
                result = public_job(jobs.get(job["id"]))
                if streaming is not None:
                    result["streaming"] = streaming
                self.send_json(200, result)
                return
            if path not in (COLLECTION, PREVIEWS):
                self.send_json(404, {"error": "not found"})
                return
            try:
                size = int(self.headers.get("Content-Length", 0))
                if not 0 < size <= MAX_REQUEST_BYTES:
                    raise InvalidData("invalid request body size")
                payload = json.loads(self.rfile.read(size))
                if not isinstance(payload, dict):
                    raise InvalidData("expected JSON object")
                if path == PREVIEWS:
                    self.send_json(202, public_preview(jobs.preview(payload.get("magnet"))))
                    return
                job = jobs.submit(payload.get("magnet"), payload.get("preview_id"),
                                  payload.get("file_indexes"), payload.get("destination", "drive"))
            except (ValueError, UnicodeError) as error:
                self.send_json(400, {"error": str(error)})
                return
            self.send_json(202, public_job(job))

        def do_GET(self):
            self.route(head=False)

        def do_HEAD(self):
            self.route(head=True)

        def route(self, head):
            split = urlsplit(self.path)
            path = split.path
            query = parse_qs(split.query)
            if path == "/healthz":
                self.send_json(200, {"status": "ok"})
                return
            if not self.authorized():
                return
            if path == COLLECTION:
                self.send_json(200, [public_job(job) for job in jobs.list()])
                return
            if path == "/magnet/drive/about":
                self.send_drive_about(query)
                return
            if path == "/magnet/drive/items":
                self.send_drive_items(query)
                return
            if path == "/magnet/drive/stream":
                self.send_drive_stream(query, head)
                return
            preview = re.fullmatch(PREVIEWS + r"/([a-f0-9]{32})", path)
            if preview:
                row = jobs.get_preview(preview.group(1))
                self.send_json(200 if row else 404, public_preview(row) if row else {"error": "preview not found"})
                return
            stream = re.fullmatch(
                COLLECTION + r"/([a-f0-9]{32})/files/(\d{1,8})/stream", path
            )
            if stream:
                self.send_stream(stream.group(1), int(stream.group(2)), head)
                return
            file_request = re.fullmatch(
                COLLECTION + r"/([a-f0-9]{32})/files/(\d{1,8})", path
            )
            if file_request:
                if head:
                    self.send_empty(405)
                else:
                    self.send_file(file_request.group(1), int(file_request.group(2)))
                return
            match = re.fullmatch(COLLECTION + r"/([a-f0-9]{32})", path)
            job = jobs.get(match.group(1)) if match else None
            if job is None:
                self.send_json(404, {"error": "job not found"})
                return
            result = public_job(job)
            if job["state"] == "downloading" and job["stream_index"] is not None:
                streaming = worker.job_streaming(job)
                if streaming is not None:
                    result["streaming"] = streaming
            self.send_json(200, result)

        def send_empty(self, status):
            self.send_response(status)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def send_drive_about(self, query):
            try:
                result = worker.drive_about(force=query.get("refresh", ["0"])[0] == "1")
            except (InvalidData, IntegrationError, OSError, ValueError) as error:
                self.send_json(502, {"connected": False, "error": str(error)})
                return
            self.send_json(200, result)

        def send_drive_items(self, query):
            try:
                result = worker.drive_items(
                    view=query.get("view", ["recent"])[0],
                    path=query.get("path", [""])[0],
                    force=query.get("refresh", ["0"])[0] == "1",
                )
            except InvalidData as error:
                self.send_json(400, {"error": str(error)})
                return
            except (IntegrationError, OSError, ValueError) as error:
                self.send_json(502, {"error": str(error)})
                return
            self.send_json(200, result)

        def send_drive_stream(self, query, head):
            try:
                relative = safe_relative(query.get("path", [""])[0], allow_empty=False)
            except InvalidData as error:
                self.send_json(400, {"error": str(error)})
                return
            self.serve_drive(relative, head)

        def send_stream(self, job_id, index, head):
            job = jobs.get(job_id)
            if job is None:
                self.send_json(404, {"error": "job not found"})
                return
            file = next(
                (item for item in json.loads(job["files"]) if item["index"] == index),
                None,
            )
            if file is None:
                self.send_json(404, {"error": "file not found"})
                return
            if job["state"] == "downloading" and job["stream_index"] != index:
                try:
                    worker.prepare_stream(job, index)
                    job = jobs.get(job_id)
                except (InvalidData, IntegrationError, ValueError):
                    pass
            worker.lease_stream(job["work_id"])
            directory = downloads / job["work_id"]
            try:
                local = stream_path(directory, file["name"])
            except InvalidData:
                local = None
            if local is not None:
                self.serve_local(job, file, local, head)
            elif file.get("drive_path"):
                self.serve_drive(f"{job['work_id']}/{file['name']}", head)
            else:
                self.send_json(404, {"error": "file not ready"})

        def serve_local(self, job, file, path, head):
            size = int(file["size"])
            parsed = parse_range(self.headers.get("Range"), size)
            if parsed is None:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start, end, partial = parsed
            # HEAD 只用于播放器探测总长度与 Range 支持，不受已下载区间限制。
            if job["state"] == "downloading" and not head:
                snapshot = worker.piece_snapshot(job)
                ready = size
                range_ready = False
                if snapshot is not None:
                    piece_size = snapshot["piece_size"]
                    first = snapshot["first"]
                    states = snapshot["states"]
                    ready = ready_prefix_bytes(states, first, size, piece_size)
                    range_ready = pieces_ready(
                        states,
                        first + start // piece_size,
                        first + end // piece_size,
                    )
                    if not range_ready and start >= ready:
                        # 靠近下载前沿时短暂等待分片落盘；远未下载区直接返回 503。
                        deadline = time.time() + 6
                        while time.time() < deadline:
                            time.sleep(0.3)
                            snapshot = worker.piece_snapshot(job)
                            if snapshot is None:
                                ready = size
                                break
                            piece_size = snapshot["piece_size"]
                            first = snapshot["first"]
                            states = snapshot["states"]
                            ready = ready_prefix_bytes(states, first, size, piece_size)
                            if ready > start:
                                range_ready = pieces_ready(
                                    states,
                                    first + start // piece_size,
                                    first + end // piece_size,
                                )
                                break
                if not range_ready:
                    if start >= ready:
                        body = json.dumps(
                            {"error": "segments not downloaded yet", "ready_bytes": ready}
                        ).encode()
                        self.send_response(503)
                        self.send_header("Content-Type", "application/json; charset=utf-8")
                        self.send_header("Content-Length", str(len(body)))
                        self.send_header("X-Ready-Bytes", str(ready))
                        self.end_headers()
                        self.wfile.write(body)
                        return
                    end = min(end, max(0, ready - 1))
            self.send_response(206 if partial else 200)
            self.send_header("Content-Type", video_content_type(file["name"]))
            self.send_header(
                "Content-Disposition",
                f"inline; filename*=UTF-8''{quote(file['name'].split('/')[-1])}",
            )
            self.send_header("Content-Length", str(end - start + 1))
            self.send_header("Accept-Ranges", "bytes")
            if partial:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if head:
                return
            self.request.settimeout(60)
            try:
                with path.open("rb") as stream:
                    stream.seek(start)
                    remaining = end - start + 1
                    while remaining:
                        # 持续续租，避免长片播放中途被清理线程删掉本地副本。
                        worker.lease_stream(job["work_id"])
                        block = stream.read(min(STREAM_CHUNK, remaining))
                        if not block:
                            break
                        self.wfile.write(block)
                        remaining -= len(block)
            except (BrokenPipeError, ConnectionResetError, TimeoutError):
                LOG.info("stream disconnected for %s", job["id"])

        def serve_drive(self, relative, head):
            parsed = urlsplit(worker.drive.serve_url)
            host = parsed.hostname or "127.0.0.1"
            port = parsed.port or 8788
            connection = None
            try:
                connection = http.client.HTTPConnection(host, port, timeout=60)
                headers = {}
                if self.headers.get("Range"):
                    headers["Range"] = self.headers["Range"]
                connection.request(
                    "HEAD" if head else "GET", "/" + quote(relative), headers=headers
                )
                response = connection.getresponse()
                if response.status not in (200, 206):
                    self.send_json(502 if response.status >= 500 else 404, {"error": "Drive stream unavailable"})
                    return
                self.send_response(response.status)
                self.send_header("Content-Type", video_content_type(relative))
                for name in ("Content-Length", "Content-Range", "Accept-Ranges", "Last-Modified", "ETag"):
                    value = response.getheader(name)
                    if value:
                        self.send_header(name, value)
                self.send_header(
                    "Content-Disposition",
                    f"inline; filename*=UTF-8''{quote(PurePosixPath(relative).name)}",
                )
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                if head:
                    return
                self.request.settimeout(60)
                while True:
                    block = response.read(STREAM_CHUNK)
                    if not block:
                        break
                    self.wfile.write(block)
            except (OSError, http.client.HTTPException) as error:
                LOG.warning("Drive stream proxy failed: %s", error)
                try:
                    self.send_json(502, {"error": "Drive stream proxy unavailable"})
                except (BrokenPipeError, OSError):
                    pass
            finally:
                if connection is not None:
                    connection.close()

        def send_file(self, job_id, index):
            job = jobs.get(job_id)
            if job is None or job["state"] != "completed" or job["destination"] != "phone":
                self.send_json(404, {"error": "file not ready"})
                return
            file = next((item for item in json.loads(job["files"]) if item["index"] == index), None)
            if file is None:
                self.send_json(404, {"error": "file not found"})
                return
            try:
                path = local_file(downloads / job["work_id"], file["name"], file["size"])
            except InvalidData as error:
                self.send_json(404, {"error": str(error)})
                return
            size = file["size"]
            parsed = parse_range(self.headers.get("Range"), size)
            if parsed is None:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start, end, partial = parsed
            self.send_response(206 if partial else 200)
            self.send_header("Content-Type", mimetypes.guess_type(path.name)[0] or "application/octet-stream")
            self.send_header("Content-Disposition", f"attachment; filename*=UTF-8''{quote(path.name)}")
            self.send_header("Content-Length", str(end - start + 1))
            self.send_header("Accept-Ranges", "bytes")
            if partial:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.end_headers()
            self.request.settimeout(60)
            try:
                with path.open("rb") as stream:
                    stream.seek(start)
                    remaining = end - start + 1
                    while remaining:
                        block = stream.read(min(256 * 1024, remaining))
                        if not block:
                            break
                        self.wfile.write(block)
                        remaining -= len(block)
            except (BrokenPipeError, ConnectionResetError, TimeoutError):
                LOG.info("phone download disconnected for %s", job_id)

        def log_message(self, message, *args):
            LOG.info(message, *args)

    return API


def initialize(root):
    root.mkdir(parents=True, exist_ok=True)
    (root / "downloads").mkdir(exist_ok=True)
    api_token = root / "api-token"
    password_file = root / "qbt-password"
    qbt_config = root / "qbt-config" / "qBittorrent" / "qBittorrent.conf"
    if not api_token.exists():
        api_token.write_text(secrets.token_urlsafe(32) + "\n", encoding="ascii")
    if not password_file.exists():
        if qbt_config.exists():
            raise ValueError("qBittorrent profile exists without its password file")
        password_file.write_text(secrets.token_urlsafe(32) + "\n", encoding="ascii")
    if not qbt_config.exists():
        qbt_config.parent.mkdir(parents=True, exist_ok=True)
        salt = secrets.token_bytes(16)
        digest = hashlib.pbkdf2_hmac("sha512", password_file.read_bytes().strip(), salt, 100_000)
        encoded = (base64.b64encode(salt) + b":" + base64.b64encode(digest)).decode()
        qbt_config.write_text(
            '[LegalNotice]\nAccepted=true\n\n[Preferences]\n'
            'Connection\\PortRangeMin=16881\nConnection\\UPnP=false\n'
            'WebUI\\Address=127.0.0.1\nWebUI\\Port=8081\n'
            f'WebUI\\Password_PBKDF2="@ByteArray({encoded})"\n',
            encoding="ascii",
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path,
                        default=Path.home() / ".local/share/lumiplayer-magnet")
    parser.add_argument("--drive", default="gdrive:LumiPlayer-Jobs")
    parser.add_argument(
        "--drive-library", default=None,
        help="云库浏览根目录，默认与 --drive 相同",
    )
    parser.add_argument(
        "--rclone-serve", default=RCLONE_SERVE_URL,
        help="本机回环 rclone serve http 地址（用于 Drive 回源播放）",
    )
    parser.add_argument("--init", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    root = args.state_dir.resolve()
    if args.init:
        initialize(root)
        return
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    jobs = Jobs(root / "jobs.sqlite3")
    api_token = (root / "api-token").read_bytes().strip()
    qbt = QBittorrent((root / "qbt-password").read_text(encoding="ascii").strip())
    drive = Drive(args.drive, args.drive_library, args.rclone_serve)
    worker = Worker(jobs, qbt, drive, root / "downloads")
    with ThreadingHTTPServer(("127.0.0.1", 8787),
                             handler_for(worker, b"Bearer " + api_token)) as api:
        threading.Thread(target=worker.run, name="magnet-worker", daemon=True).start()
        LOG.info("task API listening on 127.0.0.1:8787")
        api.serve_forever()


if __name__ == "__main__":
    main()
