"""Loopback API and persistent qBittorrent-to-Drive worker."""

import argparse
import base64
import contextlib
import hashlib
import hmac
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


class Drive:
    def __init__(self, prefix):
        self.prefix = prefix.rstrip("/")

    @staticmethod
    def run(*args):
        try:
            result = subprocess.run(
                ["rclone", *args, "--contimeout", "15s", "--timeout", "1m"],
                stdin=subprocess.DEVNULL, capture_output=True, text=True,
                encoding="utf-8", errors="replace",
            )
        except OSError as error:
            raise IntegrationError("could not run rclone") from error
        if result.returncode:
            detail = (result.stderr.strip().splitlines() or ["no diagnostic"])[-1]
            raise IntegrationError(f"rclone {args[0]} failed: {detail[:360]}")
        return result.stdout

    def upload(self, path, job_id, file):
        destination = f"{self.prefix}/{job_id}/{file['name']}"
        with path.open("rb") as stream:
            digest = hashlib.file_digest(stream, "md5").hexdigest()
        self.run("copyto", str(path), destination, "--checksum")
        remote = json.loads(self.run("lsjson", "--stat", "--hash", destination))
        hashes = {name.lower(): value for name, value in (remote.get("Hashes") or {}).items()}
        if remote.get("Size") != file["size"] or (hashes.get("md5") or "").lower() != digest:
            raise IntegrationError("Drive verification failed: size or MD5 differs")
        return {**file, "drive_path": destination, "drive_id": remote.get("ID"), "md5": digest}


class Worker:
    def __init__(self, jobs, qbt, drive, downloads):
        self.jobs = jobs
        self.qbt = qbt
        self.drive = drive
        self.downloads = downloads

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

    def step(self, job):
        directory = self.downloads / job["work_id"]
        if job["state"] == "uploading":
            self.upload(job, directory)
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
        if complete and not state.startswith("checking"):
            manifest = [
                {"index": index, "name": indexed[index]["name"], "size": indexed[index]["size"]}
                for index in sorted(indexes)
            ]
            for file in manifest:
                local_file(directory, file["name"], file["size"])
            self.qbt.pause(info_hash)
            now = time.time()
            fields = ({"state": "completed", "completed_at": now} if job["destination"] == "phone"
                      else {"state": "uploading", "upload_started_at": now})
            self.jobs.advance(job, downloaded_at=now, download_progress=1, downloaded_bytes=total,
                              total_bytes=total, files=json.dumps(manifest), title=title, **fields)
            LOG.info("job %s download complete", job["id"])
            return
        self.jobs.advance(job, state="downloading", download_progress=downloaded / total if total else 0,
                          downloaded_bytes=downloaded, total_bytes=total, title=title,
                          download_started_at=job["download_started_at"] or time.time())

    def upload(self, job, directory):
        files = json.loads(job["files"])
        for index in range(job["uploaded_files"], len(files)):
            file = files[index]
            path = local_file(directory, file["name"], file["size"])
            files[index] = self.drive.upload(path, job["id"], file)
            self.jobs.advance(job, files=json.dumps(files), uploaded_files=index + 1)
            job = self.jobs.get(job["id"])
        now = time.time()
        self.jobs.advance(job, state="completed", completed_at=now, cleanup_after=now)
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
            try:
                self.cleanup(job)
            except InvalidData as error:
                self.jobs.update(job["id"], cleanup_after=None)
                LOG.warning("job %s kept local files: %s", job["id"], error)
            except (IntegrationError, OSError, ValueError, KeyError) as error:
                self.jobs.update(job["id"], cleanup_after=time.time() + CLEANUP_RETRY_SECONDS)
                LOG.warning("job %s local cleanup will retry: %s", job["id"], error)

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


def handler_for(jobs, secret, downloads):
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
            self.wfile.write(body)

        def authorized(self):
            if hmac.compare_digest(self.headers.get("Authorization", "").encode(), secret):
                return True
            self.send_json(401, {"error": "Bearer token required"})
            return False

        def do_POST(self):
            if not self.authorized():
                return
            if self.path not in (COLLECTION, PREVIEWS):
                self.send_json(404, {"error": "not found"})
                return
            try:
                size = int(self.headers.get("Content-Length", 0))
                if not 0 < size <= MAX_REQUEST_BYTES:
                    raise InvalidData("invalid request body size")
                payload = json.loads(self.rfile.read(size))
                if not isinstance(payload, dict):
                    raise InvalidData("expected JSON object")
                if self.path == PREVIEWS:
                    self.send_json(202, public_preview(jobs.preview(payload.get("magnet"))))
                    return
                job = jobs.submit(payload.get("magnet"), payload.get("preview_id"),
                                  payload.get("file_indexes"), payload.get("destination", "drive"))
            except (ValueError, UnicodeError) as error:
                self.send_json(400, {"error": str(error)})
                return
            self.send_json(202, public_job(job))

        def do_GET(self):
            if self.path == "/healthz":
                self.send_json(200, {"status": "ok"})
                return
            if not self.authorized():
                return
            if self.path == COLLECTION:
                self.send_json(200, [public_job(job) for job in jobs.list()])
                return
            preview = re.fullmatch(PREVIEWS + r"/([a-f0-9]{32})", self.path)
            if preview:
                row = jobs.get_preview(preview.group(1))
                self.send_json(200 if row else 404, public_preview(row) if row else {"error": "preview not found"})
                return
            file_request = re.fullmatch(COLLECTION + r"/([a-f0-9]{32})/files/(\d{1,8})", self.path)
            if file_request:
                self.send_file(file_request.group(1), int(file_request.group(2)))
                return
            match = re.fullmatch(COLLECTION + r"/([a-f0-9]{32})", self.path)
            job = jobs.get(match.group(1)) if match else None
            if job is None:
                self.send_json(404, {"error": "job not found"})
                return
            self.send_json(200, public_job(job))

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
            start, end = 0, size - 1
            header = self.headers.get("Range")
            if header:
                match = re.fullmatch(r"bytes=(\d{0,19})-(\d{0,19})", header)
                if match and (match[1] or match[2]):
                    if match[1]:
                        start = int(match[1])
                        if match[2]:
                            end = min(end, int(match[2]))
                    else:
                        start = max(0, size - int(match[2]))
                else:
                    start = size
                if start > end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
            self.send_response(206 if header else 200)
            self.send_header("Content-Type", mimetypes.guess_type(path.name)[0] or "application/octet-stream")
            self.send_header("Content-Disposition", f"attachment; filename*=UTF-8''{quote(path.name)}")
            self.send_header("Content-Length", str(end - start + 1))
            self.send_header("Accept-Ranges", "bytes")
            if header:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.end_headers()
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
    worker = Worker(jobs, qbt, Drive(args.drive), root / "downloads")
    with ThreadingHTTPServer(("127.0.0.1", 8787),
                             handler_for(jobs, b"Bearer " + api_token, root / "downloads")) as api:
        threading.Thread(target=worker.run, name="magnet-worker", daemon=True).start()
        LOG.info("task API listening on 127.0.0.1:8787")
        api.serve_forever()


if __name__ == "__main__":
    main()
