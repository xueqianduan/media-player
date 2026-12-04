import hashlib
import http.client
import tempfile
import threading
import time
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path

from magnet_jobs import Jobs, Worker, handler_for, piece_layout, ready_prefix_bytes
from magnet_libtorrent import Libtorrent

try:
    import libtorrent as lt
except ImportError:
    lt = None


MAGNET = "magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10"
LOCAL_SETTINGS = {
    "listen_interfaces": "127.0.0.1:0",
    "enable_dht": False,
    "enable_lsd": False,
    "enable_upnp": False,
    "enable_natpmp": False,
}


def wait_for(check, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = check()
        if result:
            return result
        time.sleep(0.05)
    raise AssertionError("timed out waiting for torrent state")


class MagnetStreamingTest(unittest.TestCase):
    def test_engine_assignment_survives_upgrade_and_roll_back(self):
        with tempfile.TemporaryDirectory() as temp:
            db = Path(temp) / "jobs.sqlite3"
            old = Jobs(db).preview(MAGNET)
            latest = Jobs(db, "libtorrent")
            legacy_job = latest.submit(MAGNET)
            new_magnet = MAGNET[:-1] + "1"
            new_job = latest.submit(new_magnet)
            self.assertEqual(legacy_job["work_id"], old["id"])
            self.assertEqual(latest.engine(old["id"]), "qbt")
            self.assertEqual(Jobs(db).engine(new_job["work_id"]), "libtorrent")

    def test_prefix_accounts_for_file_offset_and_rejects_unknown_layout(self):
        files = [{"size": 1}, {"size": 1024, "piece_range": [0, 1]}]
        offset, size, first, _ = piece_layout(files, 1, 1024, 2)
        self.assertEqual(ready_prefix_bytes([2, 0], first, size, 1024, offset), 1023)
        files[1]["piece_range"] = [1, 1]
        with self.assertRaisesRegex(ValueError, "offsets"):
            piece_layout(files, 1, 1024, 2)

    @unittest.skipIf(lt is None, "requires the libtorrent Python bindings")
    def test_far_range_uses_verified_pieces_and_preserves_resume_data(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            downloads = root / "downloads"
            fixture = root / "seed" / "sample"
            fixture.mkdir(parents=True)
            downloads.mkdir()
            payload = hashlib.shake_256(b"verified range fixture").digest(8 * 1024 * 1024)
            (fixture / "first.bin").write_bytes(b"abc")
            (fixture / "video.mp4").write_bytes(payload)
            storage = lt.file_storage()
            storage.add_file("sample/first.bin", 3)
            storage.add_file("sample/video.mp4", len(payload))
            torrent = lt.create_torrent(storage, 128 * 1024, lt.create_torrent.v1_only)
            lt.set_piece_hashes(torrent, str(fixture.parent))
            info = lt.torrent_info(torrent.generate())
            seed = lt.session({**LOCAL_SETTINGS, "upload_rate_limit": 512 * 1024,
                               "ignore_limits_on_local_network": False})
            seed.add_torrent({"ti": info, "save_path": str(fixture.parent),
                              "flags": lt.torrent_flags.seed_mode})
            address = ("127.0.0.1", wait_for(seed.listen_port))
            jobs = Jobs(root / "jobs.sqlite3", "libtorrent")
            magnet = lt.make_magnet_uri(info)
            preview = jobs.preview(magnet)
            resume = root / "resume"
            engine = Libtorrent(lt, resume, LOCAL_SETTINGS)
            try:
                worker = Worker(jobs, None, None, downloads, engine)
                worker.resolve_preview(preview)
                handle = engine.handles[preview["info_hash"]]
                handle.connect_peer(address)
                wait_for(handle.torrent_file)
                worker.resolve_preview(preview)
                job = jobs.submit(preview_id=preview["id"], selection=[1], destination="drive")
                worker.step(job)
                self.assertEqual(jobs.get(job["id"])["state"], "downloading")
                with ThreadingHTTPServer(("127.0.0.1", 0), handler_for(worker, b"Bearer test")) as api:
                    thread = threading.Thread(target=api.serve_forever, daemon=True)
                    thread.start()
                    try:
                        start = len(payload) - 2 * 128 * 1024 - 4
                        end = start + 32
                        connection = http.client.HTTPConnection(*api.server_address, timeout=25)
                        try:
                            connection.request("GET", f"/magnet/jobs/{job['id']}/files/1/stream",
                                               headers={"Authorization": "Bearer test", "Range": f"bytes={start}-{end}"})
                            response = connection.getresponse()
                            self.assertEqual(response.status, 206)
                            self.assertEqual(response.getheader("Content-Range"), f"bytes {start}-{end}/{len(payload)}")
                            self.assertEqual(response.read(), payload[start:end + 1])
                            connection.request("GET", f"/magnet/jobs/{job['id']}/files/1/stream",
                                               headers={"Authorization": "Bearer test", "Range": "bytes=0-63"})
                            response = connection.getresponse()
                            self.assertEqual(response.status, 206)
                            self.assertEqual(response.read(), payload[:64])
                        finally:
                            connection.close()
                        _, states = engine.snapshot(job["info_hash"])
                        self.assertLess(states.count(2), len(states))
                    finally:
                        api.shutdown()
                        thread.join(timeout=2)
            finally:
                engine.close()
            self.assertTrue((resume / f"{job['info_hash']}.resume").is_file())
            restored = Libtorrent(lt, resume, LOCAL_SETTINGS)
            try:
                info_hash = job["info_hash"]
                directory = downloads / job["work_id"]
                restored.add(magnet, directory, metadata_only=True)
                self.assertTrue(restored.files(info_hash))
                wait_for(lambda: restored.snapshot(info_hash)[1][0] == 2)
                partfile = directory / f".{info_hash}.parts"
                self.assertTrue(partfile.is_file())
                restored.remove(info_hash, directory)
                wait_for(lambda: not partfile.exists())
                with (directory / "sample" / "video.mp4").open("rb") as video:
                    self.assertEqual(video.read(64), payload[:64])
            finally:
                restored.close()
                del restored
                del engine
                del seed


if __name__ == "__main__":
    unittest.main()
