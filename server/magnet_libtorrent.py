"""libtorrent adapter for the magnet worker and its HTTP range reader."""

import contextlib
import logging
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path


LOG = logging.getLogger("magnet-jobs")


class InvalidData(ValueError):
    """An invalid request or task that won't succeed if retried unchanged."""


class IntegrationError(RuntimeError):
    """A retryable error from a download or storage backend."""


class StreamPending(IntegrationError):
    """Verified bytes weren't ready before the stream request timed out."""


@dataclass
class RangeReader:
    engine: object
    handle: object
    offset: int
    piece_size: int
    last_piece: int
    priorities: set = field(default_factory=set)
    requested_piece: int | None = None
    data: bytes | None = None
    error: str | None = None

    def chunks(self, start, end, wait):
        cursor = self.offset + start
        stop = self.offset + end + 1
        while cursor < stop:
            piece, offset = divmod(cursor, self.piece_size)
            data = self.engine.read_piece(self, piece, wait)
            chunk = data[offset:offset + min(stop - cursor, self.piece_size - offset)]
            if not chunk:
                raise IntegrationError("libtorrent returned an empty piece slice")
            cursor += len(chunk)
            yield chunk


class Libtorrent:
    def __init__(self, lt, state_dir, settings=None):
        self.lt = lt
        self.state_dir = state_dir
        state_dir.mkdir(parents=True, exist_ok=True)
        categories = lt.alert.category_t
        self.session = lt.session({
            "listen_interfaces": "0.0.0.0:16882",
            "enable_upnp": False,
            "enable_natpmp": False,
            "connections_limit": 100,
            "alert_mask": int(categories.error_notification | categories.storage_notification
                              | categories.status_notification),
            **(settings or {}),
        })
        self.handles = {}
        self.readers = {}
        self.pending_saves = set()
        self.frozen = set()
        self.flushing = set()
        self.condition = threading.Condition()
        self.stopping = threading.Event()
        self.alert_thread = threading.Thread(target=self.poll_alerts, name="libtorrent-alerts", daemon=True)
        self.alert_thread.start()

    def resume_path(self, info_hash):
        return self.state_dir / f"{info_hash}.resume"

    def add(self, magnet, directory, metadata_only=False):
        with self.condition:
            params = self.lt.parse_magnet_uri(magnet)
            info_hash = str(params.info_hashes.v1)
            if info_hash in self.handles:
                return
            try:
                saved = self.lt.read_resume_data(self.resume_path(info_hash).read_bytes())
                if saved.info_hashes.v1 == params.info_hashes.v1:
                    params = saved
            except FileNotFoundError:
                pass
            except (RuntimeError, OSError) as error:
                LOG.warning("could not load libtorrent resume data for %s: %s", info_hash, error)
            params.save_path = str(directory)
            flags = self.lt.torrent_flags
            params.flags &= ~(flags.auto_managed | flags.paused | flags.sequential_download | flags.seed_mode)
            if metadata_only:
                params.flags |= flags.upload_mode
            else:
                params.flags &= ~flags.upload_mode
            try:
                self.handles[info_hash] = self.session.add_torrent(params)
            except RuntimeError as error:
                raise IntegrationError(f"libtorrent could not add torrent: {error}") from error

    def torrent(self, info_hash):
        with self.condition:
            handle = self.handles.get(info_hash)
            if handle is None:
                return None
            status = handle.status()
            return {"save_path": status.save_path, "state": str(status.state),
                    "name": status.name, "error": status.errc.message() if status.errc.value() else None}

    def files(self, info_hash):
        with self.condition:
            handle = self.handles[info_hash]
            info = handle.torrent_file()
            if info is None:
                return []
            storage = info.files()
            progress = handle.file_progress(self.lt.torrent_handle.piece_granularity)
            priorities = handle.get_file_priorities()
            files = []
            for index in range(storage.num_files()):
                flags = storage.file_flags(index)
                if flags & self.lt.file_storage.flag_pad_file:
                    continue
                if flags & self.lt.file_storage.flag_symlink:
                    raise InvalidData("torrent contains a symlink")
                size = storage.file_size(index)
                files.append({"index": index, "name": storage.file_path(index).replace("\\", "/"),
                              "size": size, "offset": storage.file_offset(index),
                              "priority": int(priorities[index]),
                              "progress": min(1, progress[index] / size) if size else 1})
            return files

    def select(self, info_hash, indexes):
        with self.condition:
            handle = self.handles[info_hash]
            info = handle.torrent_file()
            if info is None:
                raise IntegrationError("libtorrent metadata is not ready")
            handle.prioritize_files([int(index in indexes) for index in range(info.num_files())])
            handle.unset_flags(self.lt.torrent_flags.upload_mode)
            handle.resume()
            self.frozen.discard(info_hash)
            self.flushing.discard(info_hash)

    def freeze(self, info_hash):
        """Wait for pending writes before handing the completed file to rclone."""
        with self.condition:
            if info_hash in self.frozen:
                return True
            if info_hash not in self.flushing:
                handle = self.handles[info_hash]
                handle.pause()
                handle.flush_cache()
                self.flushing.add(info_hash)
            return False

    def remove(self, info_hash, directory):
        with self.condition:
            handle = self.handles.pop(info_hash, None)
            if handle is not None:
                self.session.remove_torrent(handle, self.lt.session.delete_partfile)
            else:
                # An upload can finish after restarting with no live torrent handle.
                (directory / f".{info_hash}.parts").unlink(missing_ok=True)
            self.pending_saves.discard(info_hash)
            self.frozen.discard(info_hash)
            self.flushing.discard(info_hash)
            self.resume_path(info_hash).unlink(missing_ok=True)
            self.condition.notify_all()

    def snapshot(self, info_hash):
        with self.condition:
            handle = self.handles.get(info_hash)
            if handle is None or handle.torrent_file() is None:
                return None
            states = handle.status(self.lt.torrent_handle.query_pieces).pieces
            return handle.torrent_file().piece_length(), [2 if state else 0 for state in states]

    def prime(self, info_hash, file):
        with self.condition:
            handle = self.handles[info_hash]
            if handle in self.readers or not file["size"]:
                return
            size = handle.torrent_file().piece_length()
            first = file["offset"] // size
            last = (file["offset"] + file["size"] - 1) // size
            for piece in (first, last):
                handle.set_piece_deadline(piece, 0)

    @contextlib.contextmanager
    def open_range(self, info_hash, file):
        with self.condition:
            handle = self.handles.get(info_hash)
            if handle is None or handle.torrent_file() is None:
                raise StreamPending("torrent metadata is not ready")
            size = handle.torrent_file().piece_length()
            previous = self.readers.get(handle)
            if previous is not None:
                for piece in previous.priorities:
                    handle.reset_piece_deadline(piece)
            reader = RangeReader(self, handle, file["offset"], size,
                                 (file["offset"] + file["size"] - 1) // size)
            self.readers[handle] = reader
            self.condition.notify_all()
        try:
            yield reader
        finally:
            with self.condition:
                if self.readers.get(handle) is reader:
                    for piece in reader.priorities:
                        if handle.is_valid():
                            handle.reset_piece_deadline(piece)
                    del self.readers[handle]

    def read_piece(self, reader, piece, wait):
        handle = reader.handle
        deadline = time.monotonic() + wait
        with self.condition:
            if self.readers.get(handle) is not reader or not handle.is_valid():
                raise StreamPending("playback moved to another range")
            # Keep the requested piece ahead of a small rolling prefetch window.
            ahead = min(8, max(1, (4 * 1024 * 1024) // reader.piece_size))
            window = range(piece, min(reader.last_piece + 1, piece + ahead + 1))
            for expired in reader.priorities.difference(window):
                handle.reset_piece_deadline(expired)
            reader.priorities = set(window)
            for step, item in enumerate(window):
                if not handle.have_piece(item):
                    handle.set_piece_deadline(item, 250 * step)
            reader.requested_piece = None
            reader.data = None
            reader.error = None
            while self.readers.get(handle) is reader and handle.is_valid():
                if reader.error:
                    raise IntegrationError(reader.error)
                if reader.data is not None:
                    return reader.data
                if reader.requested_piece is None and handle.have_piece(piece):
                    reader.requested_piece = piece
                    handle.read_piece(piece)
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                self.condition.wait(min(remaining, 0.1))
        raise StreamPending("verified torrent segment is not available")

    def checkpoint(self):
        for info_hash, handle in self.handles.items():
            if info_hash not in self.pending_saves and handle.need_save_resume_data():
                self.pending_saves.add(info_hash)
                flags = self.lt.save_resume_flags_t
                handle.save_resume_data(flags.save_info_dict | flags.flush_disk_cache)

    def poll_alerts(self):
        next_save = time.monotonic() + 10
        while not self.stopping.wait(0.05):
            with self.condition:
                for alert in self.session.pop_alerts():
                    self.handle_alert(alert)
                if time.monotonic() >= next_save:
                    self.checkpoint()
                    next_save = time.monotonic() + 15

    def handle_alert(self, alert):
        lt = self.lt
        if isinstance(alert, lt.read_piece_alert):
            reader = self.readers.get(alert.handle)
            if reader is not None and reader.requested_piece == alert.piece:
                if alert.error.value():
                    reader.error = alert.error.message()
                else:
                    reader.data = alert.buffer
                self.condition.notify_all()
        elif isinstance(alert, (lt.save_resume_data_alert, lt.save_resume_data_failed_alert,
                                lt.cache_flushed_alert)):
            info_hash = next((key for key, handle in self.handles.items() if handle == alert.handle), None)
            if info_hash is None:
                return
            if isinstance(alert, lt.cache_flushed_alert):
                if info_hash in self.flushing:
                    self.flushing.remove(info_hash)
                    self.frozen.add(info_hash)
                return
            self.pending_saves.discard(info_hash)
            if isinstance(alert, lt.save_resume_data_alert):
                target = self.resume_path(info_hash)
                try:
                    temp = target.with_suffix(".tmp")
                    temp.write_bytes(lt.write_resume_data_buf(alert.params))
                    temp.replace(target)
                except (OSError, RuntimeError) as error:
                    LOG.warning("could not save libtorrent resume data for %s: %s", info_hash, error)
            self.condition.notify_all()

    def close(self):
        with self.condition:
            self.session.pause()
            self.checkpoint()
            self.condition.wait_for(lambda: not self.pending_saves, timeout=5)
        self.stopping.set()
        self.alert_thread.join(timeout=2)
