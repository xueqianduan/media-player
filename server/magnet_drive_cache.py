"""Bounded, sparse-by-block cache for reads from the loopback Drive server."""

import collections
import concurrent.futures
import http.client
import logging
import re
import socket
import threading
import time
from dataclasses import dataclass, field
from urllib.parse import quote, urlsplit


LOG = logging.getLogger("magnet-jobs")
BLOCK_SIZE = 2 * 1024 * 1024
FIRST_CHUNK_BYTES = 256 * 1024
READ_CHUNK_BYTES = 64 * 1024
CACHE_BYTES = 1024 * 1024 * 1024
READ_AHEAD = 24 * 1024 * 1024
REFILL_AT = 16 * 1024 * 1024
METADATA_TTL = 60
ORIGIN_TIMEOUT = 12
CONNECT_TIMEOUT = 3
CANCEL_POLL_INTERVAL = 0.05
FOREGROUND_WORKERS = 1
BACKGROUND_WORKERS = 2


class DriveCacheError(RuntimeError):
    pass


class DriveClientCancelled(DriveCacheError):
    pass


class DriveRangeNotSatisfiable(DriveCacheError):
    def __init__(self, size=None):
        super().__init__("requested Drive range is not satisfiable")
        self.size = size


@dataclass(frozen=True)
class DriveFile:
    size: int
    etag: str | None
    modified: str | None

    @property
    def has_version(self):
        return bool(self.etag or self.modified)


@dataclass(frozen=True)
class FirstReadMetrics:
    cache_hit: bool
    reused_fetch: bool
    promoted: bool
    fg_wait_ms: float
    first_ready_ms: float


@dataclass
class PathState:
    file: DriveFile | None = None
    generation: int = 0
    updated_at: float = 0.0


def _parse_unsatisfiable_size(header):
    match = re.fullmatch(r"bytes \*/(\d+)", (header or "").strip())
    return int(match.group(1)) if match else None


@dataclass(eq=False)
class BlockStream:
    start: int
    end: int
    chunks: list[bytes] = field(default_factory=list)
    received: int = 0
    complete: bool = False
    failed: bool = False
    error: Exception | None = None

    def snapshot(self):
        return len(self.chunks), self.received

    def slice_from(self, offset, limit=None, *, chunk_count=None, received=None):
        available = self.received if received is None else received
        rel = offset - self.start
        if rel < 0 or rel >= available:
            return b""
        remaining = available - rel if limit is None else min(available - rel, limit)
        if remaining <= 0:
            return b""
        limit_chunks = len(self.chunks) if chunk_count is None else chunk_count
        out = []
        pos = 0
        for index in range(limit_chunks):
            chunk = self.chunks[index]
            chunk_end = pos + len(chunk)
            if chunk_end <= rel:
                pos = chunk_end
                continue
            take_start = max(0, rel - pos)
            take_end = min(len(chunk), take_start + remaining)
            out.append(chunk[take_start:take_end])
            remaining -= take_end - take_start
            pos = chunk_end
            if remaining <= 0:
                break
        if not out:
            return b""
        return out[0] if len(out) == 1 else b"".join(out)


@dataclass(eq=False)
class Fetch:
    path: str
    start: int
    end: int
    foreground: bool = False
    expected_file: DriveFile | None = None
    start_generation: int = 0
    publish_generation: int | None = None
    connection: socket.socket | None = None
    file: DriveFile | None = None
    actual_end: int | None = None
    error: Exception | None = None
    future: concurrent.futures.Future | None = None
    waiters: int = 0
    started: bool = False
    submitted_at: float = field(default_factory=time.monotonic)
    started_at: float | None = None
    first_ready_at: float | None = None
    cancelled: bool = False
    done: bool = False
    next_pos: int = 0
    current_block: BlockStream | None = None
    first_block: BlockStream | None = None

    def __post_init__(self):
        self.next_pos = self.start

    def try_cancel_queued(self):
        if self.started or self.future is None:
            return False
        if self.future.cancel():
            self.cancelled = True
            self.done = True
            return True
        return False

    def cancel(self):
        self.cancelled = True
        cancelled_before_start = False
        if self.future is not None:
            cancelled_before_start = self.future.cancel()
            if cancelled_before_start:
                self.done = True
        sock = self.connection
        if sock is not None:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        return cancelled_before_start


class DriveStream:
    """Active playback reader backed by DriveStreamCache."""

    def __init__(
        self,
        cache,
        path,
        req_start,
        req_end,
        *,
        prefetch_enabled=True,
        cancel_check=None,
    ):
        self._cache = cache
        self.path = path
        self.start = req_start
        self.pos = req_start
        self.end = req_end
        self.file: DriveFile | None = None
        self.generation: int | None = None
        self.first_chunk: bytes = b""
        self.metrics: FirstReadMetrics | None = None
        self._prefetch_enabled = prefetch_enabled
        self._cancel_check = cancel_check
        self._buffered = b""
        self._active_fetch: Fetch | None = None
        self._active_block: BlockStream | None = None
        self._completed = False
        self._closed = False

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        self.close(aborted=not self._completed)
        return False

    def mark_completed(self):
        self._completed = True

    def next_chunk(self):
        if self._closed:
            raise DriveCacheError("Drive stream is closed")
        if self.pos > self.end:
            return b""
        if self._buffered:
            take = min(FIRST_CHUNK_BYTES, len(self._buffered), self.end - self.pos + 1)
            chunk = self._buffered[:take]
            self._buffered = self._buffered[take:]
            with self._cache.condition:
                self.pos += len(chunk)
            return chunk
        return self._cache._read_stream_chunk(self)

    def close(self, *, aborted=None):
        if self._closed:
            return
        self._closed = True
        is_aborted = (not self._completed) if aborted is None else aborted
        self._buffered = b""
        self._cache._close_stream(self, aborted=is_aborted)


class DriveStreamCache:
    def __init__(self, url, directory, capacity=CACHE_BYTES, *, timeout=ORIGIN_TIMEOUT):
        parsed = urlsplit(url)
        self.host = parsed.hostname
        self.port = parsed.port or 80
        self.directory = directory
        self.timeout = timeout
        self.connect_timeout = min(CONNECT_TIMEOUT, timeout)
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        # The slots are private to this service. Discard any from a previous process.
        for entry in directory.glob("slot-*.bin"):
            if re.fullmatch(r"slot-\d+\.bin", entry.name):
                entry.unlink(missing_ok=True)
        slot_count = capacity // BLOCK_SIZE
        if slot_count <= 0:
            raise ValueError("Drive cache needs at least one block")
        self.slot_count = slot_count
        self.slots = collections.deque(range(slot_count))
        self.slot_readers = collections.Counter()
        self.blocks = collections.OrderedDict()
        self.path_states = collections.OrderedDict()
        self.fetches = collections.defaultdict(list)
        self.readers = collections.defaultdict(set)
        self.condition = threading.Condition()
        self.foreground_pool = concurrent.futures.ThreadPoolExecutor(
            max_workers=FOREGROUND_WORKERS, thread_name_prefix="drive-cache-fg"
        )
        self.background_pool = concurrent.futures.ThreadPoolExecutor(
            max_workers=BACKGROUND_WORKERS, thread_name_prefix="drive-cache-bg"
        )
        self.closed = False

    def _effective_read_ahead(self):
        return min(READ_AHEAD, max(BLOCK_SIZE, (self.slot_count - 1) * BLOCK_SIZE))

    def _get_or_create_path_state_locked(self, path):
        state = self.path_states.get(path)
        if state is None:
            state = PathState()
            self.path_states[path] = state
        self.path_states.move_to_end(path)
        return state

    def _trim_path_states_locked(self):
        if len(self.path_states) <= 256:
            return
        for key in list(self.path_states.keys()):
            if len(self.path_states) <= 256:
                break
            if self.readers.get(key) or self.fetches.get(key):
                continue
            del self.path_states[key]

    def _wait_with_cancel_locked(self, predicate, *, timeout, cancel_check=None):
        """Wait for predicate() under self.condition, polling cancel_check() outside the lock."""
        deadline = time.monotonic() + timeout
        while not predicate():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            if cancel_check is None:
                self.condition.wait(timeout=remaining)
                continue
            self.condition.release()
            try:
                try:
                    cancelled = bool(cancel_check())
                except OSError:
                    cancelled = True
            finally:
                self.condition.acquire()
            if cancelled:
                raise DriveClientCancelled("client disconnected while waiting for Drive range")
            if predicate():
                return True
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            self.condition.wait(timeout=min(CANCEL_POLL_INTERVAL, remaining))
        return True

    def open(self, path, offset):
        if offset < 0:
            raise DriveRangeNotSatisfiable(None)
        block_start = offset // BLOCK_SIZE * BLOCK_SIZE
        with self.condition:
            if self.closed:
                raise DriveCacheError("Drive cache is closing")
            file = self.fresh_file(path)
            if file is not None:
                return file
            fetch, _, _ = self._acquire_fetch_locked(
                path,
                block_start,
                block_start + BLOCK_SIZE,
                expected_file=None,
                is_seek=True,
            )
            self._wait_fetch_locked(fetch, lambda: fetch.file is not None, release_on_exit=True)
            return fetch.file

    def fresh_file(self, path):
        state = self.path_states.get(path)
        if state is not None and state.file is not None and time.monotonic() - state.updated_at < METADATA_TTL:
            return state.file
        return None

    def contains(self, path, start, end):
        with self.condition:
            file = self.fresh_file(path)
            if file is None or file.size <= 0 or start < 0 or end < start or start >= file.size:
                return False
            clamped_end = min(end, file.size - 1)
            first = start // BLOCK_SIZE * BLOCK_SIZE
            return all(
                (path, file, pos) in self.blocks
                for pos in range(first, clamped_end + 1, BLOCK_SIZE)
            )

    def read(self, path, file, offset):
        if offset < 0 or offset >= file.size:
            raise DriveRangeNotSatisfiable(file.size)
        block_start = offset // BLOCK_SIZE * BLOCK_SIZE
        key = (path, file, block_start)
        with self.condition:
            if self.closed:
                raise DriveCacheError("Drive cache is closing")
            self._check_version_locked(path, file)
            if key in self.blocks:
                slot = self._pin_block_locked(key)
                self.prefetch(path, file, block_start)
            else:
                slot = None
        if slot is not None:
            data = self._read_pinned_slot(slot)
            return data[offset - block_start:]

        with self.condition:
            if self.closed:
                raise DriveCacheError("Drive cache is closing")
            self._check_version_locked(path, file)
            if key in self.blocks:
                slot = self._pin_block_locked(key)
                self.prefetch(path, file, block_start)
            else:
                fetch_end = min(file.size, block_start + BLOCK_SIZE)
                fetch, _, _ = self._acquire_fetch_locked(
                    path,
                    block_start,
                    fetch_end,
                    expected_file=file,
                    is_seek=True,
                )
                self._wait_fetch_locked(
                    fetch,
                    lambda: key in self.blocks or (fetch.file is not None and fetch.file != file),
                    release_on_exit=True,
                )
                self._check_version_locked(path, file)
                if fetch.file is not None and fetch.file != file:
                    raise DriveCacheError("Drive file changed during playback")
                if key not in self.blocks:
                    raise DriveCacheError("could not read Drive block") from fetch.error
                slot = self._pin_block_locked(key)
                self.prefetch(path, file, block_start)
        data = self._read_pinned_slot(slot)
        return data[offset - block_start:]

    def open_stream(
        self,
        path,
        req_start,
        req_end=None,
        *,
        cache_only=False,
        first_chunk_bytes=FIRST_CHUNK_BYTES,
        cancel_check=None,
    ):
        t0 = time.monotonic()
        if req_start < 0 or (req_end is not None and req_end < req_start):
            raise DriveRangeNotSatisfiable(None)
        if cancel_check is not None:
            try:
                cancelled = bool(cancel_check())
            except OSError:
                cancelled = True
            if cancelled:
                raise DriveClientCancelled("client disconnected before opening Drive stream")
        block_start = req_start // BLOCK_SIZE * BLOCK_SIZE
        block_end = block_start + BLOCK_SIZE
        stream = DriveStream(
            self,
            path,
            req_start,
            req_end,
            prefetch_enabled=not cache_only,
            cancel_check=cancel_check,
        )

        # Fast path: check disk cache hit under lock.
        pinned_slot = None
        with self.condition:
            if self.closed:
                raise DriveCacheError("Drive cache is closing")
            file = self.fresh_file(path)
            if file is not None:
                if file.size <= 0 or req_start >= file.size:
                    raise DriveRangeNotSatisfiable(file.size)
                key = (path, file, block_start)
                if key in self.blocks:
                    pinned_slot = self._pin_block_locked(key)
                    state = self.path_states.get(path)
                    stream.file = file
                    stream.generation = state.generation if state is not None else None
                    stream.end = min(req_end, file.size - 1) if req_end is not None else file.size - 1
                    self.readers[path].add(stream)
                    if stream._prefetch_enabled:
                        self.prefetch(path, file, block_start)
                elif cache_only:
                    raise DriveCacheError("requested small range is not cached")
            elif cache_only:
                raise DriveCacheError("requested small range metadata is not cached")

        if pinned_slot is not None:
            try:
                data = self._read_pinned_slot(pinned_slot)
            except OSError:
                with self.condition:
                    self._remove_reader_locked(stream)
                raise
            rel_start = req_start - block_start
            rel_end = min(len(data), stream.end - block_start + 1)
            available = data[rel_start:rel_end]
            first_limit = min(first_chunk_bytes, len(available))
            stream.first_chunk = available[:first_limit]
            stream._buffered = available[first_limit:]
            with self.condition:
                stream.pos = req_start + len(stream.first_chunk)
            stream.metrics = FirstReadMetrics(
                cache_hit=True,
                reused_fetch=False,
                promoted=False,
                fg_wait_ms=0.0,
                first_ready_ms=(time.monotonic() - t0) * 1000.0,
            )
            return stream

        # Cache miss: acquire or start foreground fetch from the exact requested byte offset.
        fetch = None
        attached = False
        reused = False
        promoted = False
        try:
            with self.condition:
                if self.closed:
                    raise DriveCacheError("Drive cache is closing")
                file = self.fresh_file(path)
                if file is not None and (file.size <= 0 or req_start >= file.size):
                    raise DriveRangeNotSatisfiable(file.size)
                fetch_end = block_end if req_end is None else min(block_end, req_end + 1)
                if file is not None:
                    fetch_end = min(fetch_end, file.size)
                fetch, reused, promoted = self._acquire_fetch_locked(
                    path,
                    req_start,
                    fetch_end,
                    expected_file=None,
                    is_seek=True,
                )
                fetch.waiters += 1
                attached = True
                self.readers[path].add(stream)

                active_block = None

                def pick_block():
                    nonlocal active_block
                    if active_block is not None:
                        return active_block
                    candidate = fetch.first_block if fetch.foreground else fetch.current_block
                    if candidate is not None and candidate.start <= req_start < candidate.end:
                        active_block = candidate
                    return active_block

                def first_ready():
                    if fetch.error is not None:
                        return False
                    if fetch.file is None:
                        return False
                    if fetch.file.size <= 0 or req_start >= fetch.file.size:
                        return True
                    client_end = (
                        min(req_end, fetch.file.size - 1)
                        if req_end is not None
                        else fetch.file.size - 1
                    )
                    first_block_end = min(block_end - 1, client_end)
                    target = min(first_chunk_bytes, first_block_end - req_start + 1)
                    if (path, fetch.file, block_start) in self.blocks:
                        return True
                    blk = pick_block()
                    if blk is None or blk.failed:
                        return False
                    available = blk.start + blk.received - req_start
                    return available >= target or (blk.complete and available > 0)

                deadline_ok = self._wait_with_cancel_locked(
                    lambda: first_ready() or fetch.done or fetch.cancelled or self.closed,
                    timeout=self.timeout + 2,
                    cancel_check=cancel_check,
                )
                if not deadline_ok:
                    raise DriveCacheError("waiting for the Drive range timed out")
                if isinstance(fetch.error, DriveRangeNotSatisfiable):
                    raise fetch.error
                if fetch.file is not None and (fetch.file.size <= 0 or req_start >= fetch.file.size):
                    raise DriveRangeNotSatisfiable(fetch.file.size)
                if not first_ready():
                    raise DriveCacheError("could not read Drive range") from fetch.error

                resolved_file = fetch.file
                client_end = (
                    min(req_end, resolved_file.size - 1)
                    if req_end is not None
                    else resolved_file.size - 1
                )
                stream.file = resolved_file
                stream.generation = fetch.publish_generation
                stream.end = client_end
                first_block_end = min(block_end - 1, client_end)
                first_target = min(first_chunk_bytes, first_block_end - req_start + 1)

                if stream._prefetch_enabled:
                    self.prefetch(path, resolved_file, block_start)

                if reused:
                    if fetch.started_at is not None and fetch.started_at > t0:
                        fg_wait_ms = (fetch.started_at - t0) * 1000.0
                    else:
                        fg_wait_ms = 0.0
                else:
                    if fetch.started_at is not None:
                        fg_wait_ms = max(0.0, (fetch.started_at - fetch.submitted_at) * 1000.0)
                    else:
                        fg_wait_ms = 0.0

                blk = pick_block()
                disk_slot = None
                chunk_snapshot = None
                if blk is not None and (blk.start + blk.received > req_start):
                    chunk_count, received = blk.snapshot()
                    chunk_snapshot = (blk, chunk_count, received)
                    stream._active_block = blk
                    if not blk.complete:
                        stream._active_fetch = fetch
                        attached = False  # Ownership transferred to stream.
                elif (path, resolved_file, block_start) in self.blocks:
                    disk_slot = self._pin_block_locked((path, resolved_file, block_start))
                else:
                    raise DriveCacheError("initial Drive block unavailable") from fetch.error

                if attached:
                    fetch.waiters -= 1
                    attached = False

            if chunk_snapshot is not None:
                blk, chunk_count, received = chunk_snapshot
                first_chunk = blk.slice_from(
                    req_start,
                    first_target,
                    chunk_count=chunk_count,
                    received=received,
                )
                if not first_chunk:
                    raise DriveCacheError("empty initial Drive chunk")
                stream.first_chunk = first_chunk
                with self.condition:
                    stream.pos = req_start + len(first_chunk)
                    if stream.pos >= blk.end or stream.pos > stream.end:
                        self._detach_stream_fetch_locked(stream)
            else:
                data = self._read_pinned_slot(disk_slot)
                rel_start = req_start - block_start
                rel_end = min(len(data), stream.end - block_start + 1)
                available = data[rel_start:rel_end]
                first_limit = min(first_target, len(available))
                stream.first_chunk = available[:first_limit]
                stream._buffered = available[first_limit:]
                with self.condition:
                    stream.pos = req_start + len(stream.first_chunk)

            stream.metrics = FirstReadMetrics(
                cache_hit=False,
                reused_fetch=reused,
                promoted=promoted,
                fg_wait_ms=fg_wait_ms,
                first_ready_ms=(time.monotonic() - t0) * 1000.0,
            )
            return stream
        except Exception:
            with self.condition:
                if attached and fetch is not None:
                    attached = False
                    self._release_fetch_waiter_locked(fetch)
                self._detach_stream_fetch_locked(stream)
                self._remove_reader_locked(stream)
                self._cancel_unneeded_background_locked(path)
                self.condition.notify_all()
            raise

    def _read_stream_chunk(self, stream):
        path = stream.path
        file = stream.file

        # 1. Continue draining an attached in-memory BlockStream before moving to the next block.
        while stream._active_block is not None:
            blk = stream._active_block
            block_limit = min(blk.end, stream.end + 1)
            if stream.pos >= block_limit:
                with self.condition:
                    self._detach_stream_fetch_locked(stream)
                break
            with self.condition:
                if self.closed:
                    raise DriveCacheError("Drive cache is closing")
                self._check_version_locked(path, file, stream.generation)
                fetch = stream._active_fetch
                deadline_ok = self._wait_with_cancel_locked(
                    lambda: (
                        blk.start + blk.received > stream.pos
                        or blk.complete
                        or blk.failed
                        or self._version_changed_locked(path, file, stream.generation)
                        or (fetch is not None and (fetch.done or fetch.cancelled))
                        or self.closed
                    ),
                    timeout=self.timeout + 2,
                    cancel_check=stream._cancel_check,
                )
                if not deadline_ok:
                    raise DriveCacheError("waiting for the Drive range timed out")
                self._check_version_locked(path, file, stream.generation)
                if blk.failed:
                    err = blk.error or (fetch.error if fetch is not None else None)
                    self._detach_stream_fetch_locked(stream)
                    raise DriveCacheError("Drive stream interrupted") from err
                if blk.start + blk.received > stream.pos:
                    chunk_count, received = blk.snapshot()
                    done_with_block = blk.complete
                else:
                    err = blk.error or (fetch.error if fetch is not None else None)
                    self._detach_stream_fetch_locked(stream)
                    raise DriveCacheError("Drive stream interrupted") from err
            chunk = blk.slice_from(
                stream.pos,
                min(FIRST_CHUNK_BYTES, block_limit - stream.pos),
                chunk_count=chunk_count,
                received=received,
            )
            if not chunk:
                raise DriveCacheError("Drive stream produced empty chunk")
            with self.condition:
                stream.pos += len(chunk)
                if stream.pos >= block_limit or (done_with_block and stream.pos >= blk.start + received):
                    self._detach_stream_fetch_locked(stream)
            return chunk

        # 2. Fetch or read the next block starting at stream.pos.
        block_start = stream.pos // BLOCK_SIZE * BLOCK_SIZE
        block_end = min(file.size, block_start + BLOCK_SIZE)
        key = (path, file, block_start)

        pinned_slot = None
        chunk_snapshot = None
        with self.condition:
            if self.closed:
                raise DriveCacheError("Drive cache is closing")
            self._check_version_locked(path, file, stream.generation)
            if key in self.blocks:
                pinned_slot = self._pin_block_locked(key)
                if stream._prefetch_enabled:
                    self.prefetch(path, file, block_start)
            else:
                fetch, _, _ = self._acquire_fetch_locked(
                    path,
                    block_start,
                    block_end,
                    expected_file=file,
                    is_seek=False,
                )
                fetch.waiters += 1
                attached = True
                active_block = None

                def pick_next_block():
                    nonlocal active_block
                    if active_block is not None:
                        return active_block
                    candidate = fetch.first_block if fetch.foreground else fetch.current_block
                    if candidate is not None and candidate.start == block_start:
                        active_block = candidate
                    return active_block

                def next_ready():
                    if key in self.blocks:
                        return True
                    if fetch.file is not None and fetch.file != file:
                        return True
                    if fetch.error is not None:
                        return False
                    blk = pick_next_block()
                    if blk is None or blk.failed:
                        return False
                    return blk.start + blk.received > stream.pos or blk.complete

                try:
                    deadline_ok = self._wait_with_cancel_locked(
                        lambda: (
                            next_ready()
                            or self._version_changed_locked(path, file, stream.generation)
                            or fetch.done
                            or fetch.cancelled
                            or self.closed
                        ),
                        timeout=self.timeout + 2,
                        cancel_check=stream._cancel_check,
                    )
                    if not deadline_ok:
                        raise DriveCacheError("waiting for the Drive range timed out")
                    self._check_version_locked(path, file, stream.generation)
                    if fetch.file is not None and fetch.file != file:
                        raise DriveCacheError("Drive file changed during playback")
                    if not next_ready():
                        raise DriveCacheError("could not read Drive range") from fetch.error
                    if stream._prefetch_enabled:
                        self.prefetch(path, file, block_start)
                    if key in self.blocks:
                        pinned_slot = self._pin_block_locked(key)
                    else:
                        blk = pick_next_block()
                        if blk is None or blk.start + blk.received <= stream.pos:
                            raise DriveCacheError("Drive block unavailable") from fetch.error
                        chunk_count, received = blk.snapshot()
                        chunk_snapshot = (blk, chunk_count, received)
                        stream._active_block = blk
                        if not blk.complete:
                            stream._active_fetch = fetch
                            attached = False
                finally:
                    if attached:
                        attached = False
                        self._release_fetch_waiter_locked(fetch)

        if pinned_slot is not None:
            data = self._read_pinned_slot(pinned_slot)
            rel_start = stream.pos - block_start
            rel_end = min(len(data), stream.end - block_start + 1)
            available = data[rel_start:rel_end]
            if not available:
                raise DriveCacheError("empty cached Drive block")
            take = min(FIRST_CHUNK_BYTES, len(available))
            chunk = available[:take]
            stream._buffered = available[take:]
            with self.condition:
                stream.pos += len(chunk)
            return chunk

        blk, chunk_count, received = chunk_snapshot
        block_limit = min(blk.end, stream.end + 1)
        chunk = blk.slice_from(
            stream.pos,
            min(FIRST_CHUNK_BYTES, block_limit - stream.pos),
            chunk_count=chunk_count,
            received=received,
        )
        if not chunk:
            raise DriveCacheError("Drive stream produced empty chunk")
        with self.condition:
            stream.pos += len(chunk)
            if stream.pos >= block_limit:
                self._detach_stream_fetch_locked(stream)
        return chunk

    def _release_fetch_waiter_locked(self, fetch):
        if fetch.waiters > 0:
            fetch.waiters -= 1
        if (
            fetch.foreground
            and not fetch.done
            and fetch.waiters == 0
            and not (fetch.first_block is not None and fetch.first_block.complete)
        ):
            if fetch.cancel():
                self.remove(fetch)
            self.condition.notify_all()

    def _detach_stream_fetch_locked(self, stream):
        fetch = stream._active_fetch
        stream._active_fetch = None
        stream._active_block = None
        if fetch is not None:
            self._release_fetch_waiter_locked(fetch)

    def _remove_reader_locked(self, stream):
        readers = self.readers.get(stream.path)
        if readers is not None:
            readers.discard(stream)
            if not readers:
                del self.readers[stream.path]

    def _close_stream(self, stream, *, aborted):
        with self.condition:
            self._detach_stream_fetch_locked(stream)
            self._remove_reader_locked(stream)
            if aborted or self.readers.get(stream.path):
                self._cancel_unneeded_background_locked(stream.path)
            self._trim_path_states_locked()
            self.condition.notify_all()

    def _reader_needs_fetch_locked(self, reader, fetch):
        if reader.file is not None and fetch.file is not None and reader.file != fetch.file:
            return False
        if reader.file is not None and fetch.expected_file is not None and reader.file != fetch.expected_file:
            return False
        if reader.end is not None and fetch.next_pos > reader.end:
            return False
        reader_block = reader.pos // BLOCK_SIZE * BLOCK_SIZE
        window_end = reader_block + BLOCK_SIZE + self._effective_read_ahead()
        return reader_block <= fetch.next_pos <= window_end

    def _position_needs_fetch_locked(self, req_start, fetch, expected_file=None):
        if expected_file is not None:
            if fetch.file is not None and fetch.file != expected_file:
                return False
            if fetch.expected_file is not None and fetch.expected_file != expected_file:
                return False
        block_start = req_start // BLOCK_SIZE * BLOCK_SIZE
        window_end = block_start + BLOCK_SIZE + self._effective_read_ahead()
        return block_start <= fetch.next_pos <= window_end

    def _cancel_unneeded_background_locked(self, path, *, keep_start=None, keep_file=None):
        active_readers = self.readers.get(path, ())
        state = self.path_states.get(path)
        current_file = state.file if state is not None else None
        for fetch in list(self.fetches.get(path, ())):
            if fetch.foreground or fetch.cancelled or fetch.done or fetch.waiters > 0:
                continue
            if current_file is not None:
                fetch_ver = fetch.file or fetch.expected_file
                if fetch_ver is not None and fetch_ver != current_file:
                    if fetch.cancel():
                        self.remove(fetch)
                    continue
            if keep_start is not None and self._position_needs_fetch_locked(keep_start, fetch, keep_file):
                continue
            if any(self._reader_needs_fetch_locked(reader, fetch) for reader in active_readers):
                continue
            if fetch.cancel():
                self.remove(fetch)

    def _acquire_fetch_locked(self, path, start, end, *, expected_file, is_seek):
        """Find a reusable fetch, promote a queued background fetch, or start a foreground fetch.
        Caller holds self.condition. Returns (fetch, reused, promoted).
        """
        block_start = start // BLOCK_SIZE * BLOCK_SIZE
        active = list(self.fetches.get(path, ()))

        # 1. Reuse an active foreground fetch covering [start, end) or the same block.
        for fetch in active:
            if not fetch.foreground or fetch.cancelled or fetch.done or fetch.error is not None:
                continue
            if expected_file is not None and fetch.file is not None and fetch.file != expected_file:
                continue
            if fetch.start <= start < fetch.end and (fetch.end >= end or fetch.end % BLOCK_SIZE == 0):
                return fetch, True, False

        # 2. Reuse a running background fetch currently downloading the exact same block.
        for fetch in active:
            if fetch.foreground or fetch.cancelled or fetch.done or fetch.error is not None or not fetch.started:
                continue
            if expected_file is not None and fetch.file is not None and fetch.file != expected_file:
                continue
            if fetch.next_pos == block_start:
                if start == block_start:
                    return fetch, True, False
                blk = fetch.current_block
                if blk is not None and not blk.failed and blk.start + blk.received > start:
                    return fetch, True, False

        # 3. Promote a queued (not yet started) background fetch covering block_start.
        promoted = False
        for fetch in active:
            if fetch.foreground or fetch.cancelled or fetch.done or fetch.started:
                continue
            if not (fetch.start <= block_start < fetch.end):
                continue
            if fetch.try_cancel_queued():
                self.remove(fetch)
                promoted = True
                break
            # The background worker picked it up concurrently; reuse if aligned on our block.
            if (
                fetch.next_pos == block_start
                and start == block_start
                and (expected_file is None or fetch.file is None or fetch.file == expected_file)
            ):
                return fetch, True, False

        if is_seek:
            self._cancel_unneeded_background_locked(path, keep_start=start, keep_file=expected_file)

        fetch = self._submit_locked(
            path,
            start,
            end,
            foreground=True,
            expected_file=expected_file,
        )
        return fetch, False, promoted

    def _submit_locked(self, path, start, end, *, foreground, expected_file=None):
        if self.closed:
            raise DriveCacheError("Drive cache is closing")
        state = self._get_or_create_path_state_locked(path)
        fetch = Fetch(
            path=path,
            start=start,
            end=end,
            foreground=foreground,
            expected_file=expected_file,
            start_generation=state.generation,
        )
        self.fetches[path].append(fetch)
        pool = self.foreground_pool if foreground else self.background_pool
        fetch.future = pool.submit(self.fill, fetch)
        return fetch

    def find(self, path, start):
        return next(
            (
                fetch
                for fetch in self.fetches.get(path, ())
                if not fetch.cancelled and not fetch.done and fetch.next_pos <= start < fetch.end
            ),
            None,
        )

    def start(self, path, start, end, *, urgent=False, expected_file=None):
        if self.closed:
            raise DriveCacheError("Drive cache is closing")
        if urgent:
            self._cancel_unneeded_background_locked(path, keep_start=start, keep_file=expected_file)
        return self._submit_locked(
            path,
            start,
            end,
            foreground=urgent,
            expected_file=expected_file,
        )

    def prefetch(self, path, file, start):
        if self.closed or not file.has_version:
            return
        state = self.path_states.get(path)
        if state is not None and state.file is not None and state.file != file:
            return
        read_ahead = self._effective_read_ahead()
        refill_at = min(REFILL_AT, read_ahead)
        trigger = min(file.size, start + BLOCK_SIZE + refill_at)
        window_end = min(file.size, start + BLOCK_SIZE + read_ahead)
        if start + BLOCK_SIZE >= trigger:
            return
        active = [
            fetch
            for fetch in self.fetches.get(path, ())
            if not fetch.cancelled and not fetch.done and (fetch.file is None or fetch.file == file)
        ]
        for candidate in range(start + BLOCK_SIZE, trigger, BLOCK_SIZE):
            if (path, file, candidate) in self.blocks:
                continue
            if any(fetch.next_pos <= candidate < fetch.end for fetch in active):
                return
            fetch_end = candidate + BLOCK_SIZE
            while fetch_end < window_end:
                if (path, file, fetch_end) in self.blocks:
                    break
                if any(fetch.next_pos <= fetch_end < fetch.end for fetch in active):
                    break
                fetch_end += BLOCK_SIZE
            fetch_end = min(file.size, fetch_end)
            if fetch_end > candidate:
                self._submit_locked(
                    path,
                    candidate,
                    fetch_end,
                    foreground=False,
                    expected_file=file,
                )
            return

    def _wait_fetch_locked(self, fetch, ready, *, release_on_exit=True, cancel_check=None):
        fetch.waiters += 1
        try:
            if not self._wait_with_cancel_locked(
                lambda: ready() or fetch.done or fetch.cancelled or self.closed,
                timeout=self.timeout + 2,
                cancel_check=cancel_check,
            ):
                raise DriveCacheError("waiting for the Drive range timed out")
            if isinstance(fetch.error, DriveRangeNotSatisfiable):
                raise fetch.error
            if not ready():
                raise DriveCacheError("could not read Drive range") from fetch.error
        finally:
            if release_on_exit:
                self._release_fetch_waiter_locked(fetch)

    def _version_changed_locked(self, path, file, generation=None):
        state = self.path_states.get(path)
        if state is None:
            return False
        if state.file is not None and state.file != file:
            return True
        if generation is not None and state.generation != generation:
            return True
        return False

    def _check_version_locked(self, path, file, generation=None):
        if self._version_changed_locked(path, file, generation):
            raise DriveCacheError("Drive file changed during playback")

    def _accept_response_version_locked(self, fetch, file):
        """Validate upstream version against per-path generation.
        Caller holds self.condition.
        Returns (accepted, version_mismatch, reclaimed_slots).
        """
        state = self._get_or_create_path_state_locked(fetch.path)
        self._trim_path_states_locked()
        now = time.monotonic()

        if state.generation > fetch.start_generation:
            if state.file == file:
                state.updated_at = now
                fetch.file = file
                fetch.publish_generation = state.generation
                mismatch = fetch.expected_file is not None and fetch.expected_file != file
                return True, mismatch, []
            return False, False, []

        reclaimed = []
        if state.file is None:
            state.generation += 1
            state.file = file
            state.updated_at = now
        elif state.file == file:
            state.updated_at = now
        else:
            old_file = state.file
            state.generation += 1
            state.file = file
            state.updated_at = now
            for key in list(self.blocks.keys()):
                if key[0] == fetch.path and key[1] != file:
                    slot = self.blocks[key]
                    if self.slot_readers[slot] == 0:
                        del self.blocks[key]
                        reclaimed.append(slot)
            for other in list(self.fetches.get(fetch.path, ())):
                if (
                    other is not fetch
                    and not other.foreground
                    and not other.cancelled
                    and not other.done
                    and other.waiters == 0
                    and (other.file == old_file or other.expected_file == old_file)
                ):
                    if other.cancel():
                        self.remove(other)

        fetch.file = file
        fetch.publish_generation = state.generation
        mismatch = fetch.expected_file is not None and fetch.expected_file != file
        return True, mismatch, reclaimed

    def _release_reclaimed_slots(self, reclaimed):
        if not reclaimed:
            return
        for slot in reclaimed:
            try:
                self.slot_path(slot).unlink(missing_ok=True)
            except OSError:
                pass
        with self.condition:
            for slot in reclaimed:
                self.slots.appendleft(slot)
            self.condition.notify_all()

    def _pin_block_locked(self, key):
        slot = self.blocks[key]
        self.blocks.move_to_end(key)
        self.slot_readers[slot] += 1
        return slot

    def _read_pinned_slot(self, slot):
        try:
            return self.slot_path(slot).read_bytes()
        finally:
            with self.condition:
                remaining = self.slot_readers[slot] - 1
                if remaining <= 0:
                    self.slot_readers.pop(slot, None)
                    self.condition.notify_all()
                else:
                    self.slot_readers[slot] = remaining

    def slot_path(self, slot):
        return self.directory / f"slot-{slot}.bin"

    def _claim_slot_locked(self):
        if self.closed:
            return None
        if self.slots:
            return self.slots.popleft()
        for key, slot in self.blocks.items():
            if self.slot_readers[slot] == 0:
                del self.blocks[key]
                return slot
        return None

    def _cannot_publish_cache_locked(self, path, file, key, generation, fetch):
        if self.closed or key in self.blocks:
            return True
        if fetch is not None and fetch.cancelled:
            return True
        state = self.path_states.get(path)
        if state is not None:
            if state.file is not None and state.file != file:
                return True
            if generation is not None and state.generation != generation:
                return True
        return False

    def put(self, key, data, *, generation=None, fetch=None):
        path, file, _ = key
        with self.condition:
            if self._cannot_publish_cache_locked(path, file, key, generation, fetch):
                return False
            slot = self._claim_slot_locked()
            if slot is None:
                return False
        try:
            self.slot_path(slot).write_bytes(data)
        except OSError:
            try:
                self.slot_path(slot).unlink(missing_ok=True)
            except OSError:
                pass
            with self.condition:
                self.slots.appendleft(slot)
                self.condition.notify_all()
            raise
        discard = False
        with self.condition:
            if self._cannot_publish_cache_locked(path, file, key, generation, fetch):
                discard = True
            else:
                self.blocks[key] = slot
                self.condition.notify_all()
        if discard:
            try:
                self.slot_path(slot).unlink(missing_ok=True)
            except OSError:
                pass
            with self.condition:
                self.slots.appendleft(slot)
                self.condition.notify_all()
            return False
        return True

    def remove(self, fetch):
        active = self.fetches.get(fetch.path)
        if active is None:
            return
        if fetch in active:
            active.remove(fetch)
        if not active:
            del self.fetches[fetch.path]

    def fill(self, fetch):
        with self.condition:
            if fetch.cancelled or self.closed:
                fetch.done = True
                self.remove(fetch)
                self._trim_path_states_locked()
                self.condition.notify_all()
                return
            fetch.started = True
            fetch.started_at = time.monotonic()

        connection = http.client.HTTPConnection(self.host, self.port, timeout=self.connect_timeout)
        try:
            connection.connect()
            with self.condition:
                if fetch.cancelled or self.closed:
                    return
                fetch.connection = connection.sock
            if connection.sock is not None:
                connection.sock.settimeout(self.timeout)
            connection.request(
                "GET",
                "/" + quote(fetch.path),
                headers={"Range": f"bytes={fetch.start}-{fetch.end - 1}"},
            )
            with connection.getresponse() as response:
                if response.status == 416:
                    size = _parse_unsatisfiable_size(response.getheader("Content-Range", ""))
                    raise DriveRangeNotSatisfiable(size)
                content_range = re.fullmatch(
                    r"bytes (\d+)-(\d+)/(\d+)", response.getheader("Content-Range", "")
                )
                if response.status != 206 or content_range is None:
                    raise DriveCacheError(f"unexpected Drive range status {response.status}")
                start, end, size = map(int, content_range.groups())
                if start != fetch.start or end != min(size, fetch.end) - 1 or end < start or size <= 0:
                    raise DriveCacheError("invalid range returned by Drive")
                content_length = response.getheader("Content-Length")
                if content_length is not None:
                    try:
                        declared = int(content_length)
                    except ValueError as exc:
                        raise DriveCacheError("invalid Content-Length returned by Drive") from exc
                    if declared != end - start + 1:
                        raise DriveCacheError("Content-Length does not match Content-Range")
                etag = (response.getheader("ETag") or "").strip() or None
                modified = (response.getheader("Last-Modified") or "").strip() or None
                file = DriveFile(size, etag, modified)
                if not file.has_version:
                    raise DriveCacheError("Drive response missing ETag and Last-Modified")

                with self.condition:
                    if fetch.cancelled or self.closed:
                        return
                    accepted, version_mismatch, reclaimed = self._accept_response_version_locked(
                        fetch, file
                    )
                    if not accepted:
                        raise DriveCacheError("stale Drive version response discarded")
                    fetch.actual_end = end
                    self.condition.notify_all()
                self._release_reclaimed_slots(reclaimed)
                if version_mismatch:
                    raise DriveCacheError("Drive file changed during playback")

                pos = start
                while pos <= end:
                    block_end = (end + 1) if fetch.foreground else min(pos + BLOCK_SIZE, end + 1)
                    count = block_end - pos
                    block = BlockStream(pos, block_end)
                    with self.condition:
                        if fetch.cancelled or self.closed:
                            return
                        fetch.current_block = block
                        if fetch.foreground:
                            fetch.first_block = block
                    remaining = count
                    first_threshold = min(FIRST_CHUNK_BYTES, count)
                    while remaining > 0:
                        piece = response.read(min(READ_CHUNK_BYTES, remaining))
                        if not piece:
                            raise DriveCacheError("Drive returned a truncated block")
                        remaining -= len(piece)
                        with self.condition:
                            if fetch.cancelled or self.closed:
                                block.failed = True
                                self.condition.notify_all()
                                return
                            block.chunks.append(piece)
                            block.received += len(piece)
                            if fetch.first_ready_at is None and block.received >= first_threshold:
                                fetch.first_ready_at = time.monotonic()
                            self.condition.notify_all()

                    # Upstream block is complete and valid; expose it to readers before disk caching.
                    with self.condition:
                        if fetch.cancelled or self.closed:
                            block.failed = True
                            self.condition.notify_all()
                            return
                        block.complete = True
                        self.condition.notify_all()

                    can_cache = (
                        pos % BLOCK_SIZE == 0
                        and count == min(BLOCK_SIZE, file.size - pos)
                    )
                    if can_cache:
                        data = block.chunks[0] if len(block.chunks) == 1 else b"".join(block.chunks)
                        try:
                            self.put(
                                (fetch.path, file, pos),
                                data,
                                generation=fetch.publish_generation,
                                fetch=fetch,
                            )
                        except OSError as error:
                            LOG.warning(
                                "drive_cache stage=cache_write error=%s",
                                type(error).__name__,
                            )
                    with self.condition:
                        fetch.next_pos = block_end
                        fetch.current_block = None
                        self.condition.notify_all()
                    pos = block_end
        except (OSError, http.client.HTTPException, DriveCacheError) as error:
            with self.condition:
                fetch.error = error
                if fetch.current_block is not None and not fetch.current_block.complete:
                    fetch.current_block.failed = True
                    fetch.current_block.error = error
        finally:
            with self.condition:
                fetch.connection = None
            connection.close()
            with self.condition:
                fetch.done = True
                if fetch.current_block is not None and not fetch.current_block.complete:
                    fetch.current_block.failed = True
                    fetch.current_block.error = fetch.error
                fetch.current_block = None
                self.remove(fetch)
                self._trim_path_states_locked()
                self.condition.notify_all()

    def close(self):
        with self.condition:
            self.closed = True
            for windows in list(self.fetches.values()):
                for fetch in list(windows):
                    if fetch.cancel():
                        self.remove(fetch)
            self.condition.notify_all()
        self.foreground_pool.shutdown(wait=True, cancel_futures=True)
        self.background_pool.shutdown(wait=True, cancel_futures=True)
