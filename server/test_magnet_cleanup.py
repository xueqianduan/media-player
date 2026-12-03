import hashlib
import json
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock

from magnet_jobs import IntegrationError, Jobs, Worker


MAGNET = 'magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10'


class MagnetCleanupTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        self.downloads = root / 'downloads'
        self.jobs = Jobs(root / 'jobs.sqlite3')
        self.job = self.jobs.submit(MAGNET)
        self.directory = self.downloads / self.job['work_id']
        self.directory.mkdir(parents=True)
        self.local = self.directory / 'sample.mp4'
        payload = b'checked video bytes'
        self.local.write_bytes(payload)
        self.file = {'index': 0, 'name': self.local.name, 'size': len(payload)}
        self.jobs.advance(self.job, state='uploading', files=json.dumps([self.file]))
        self.qbt = Mock()
        self.qbt.torrent.return_value = {'save_path': str(self.directory)}
        self.qbt.remove.side_effect = lambda _: setattr(self.qbt.torrent, 'return_value', None)
        self.drive = Mock()
        self.verified = {
            **self.file,
            'drive_path': 'gdrive:LumiPlayer-Jobs/example/sample.mp4',
            'md5': hashlib.md5(payload).hexdigest(),
        }
        self.drive.upload.return_value = self.verified
        self.worker = Worker(self.jobs, self.qbt, self.drive, self.downloads)

    def upload(self):
        self.worker.upload(self.jobs.get(self.job['id']), self.directory)

    def test_verified_file_is_released_after_worker_restart(self):
        extra = self.directory / 'unverified.txt'
        extra.write_text('keep', encoding='utf-8')
        self.upload()
        self.assertTrue(self.local.exists())

        restarted = Worker(Jobs(self.jobs.path), self.qbt, self.drive, self.downloads)
        restarted.release_completed()
        result = self.jobs.get(self.job['id'])
        self.assertEqual(result['state'], 'completed')
        self.assertEqual(json.loads(result['files']), [self.verified])
        self.assertIsNone(result['cleanup_after'])
        self.assertFalse(self.local.exists())
        self.assertTrue(extra.exists())
        self.qbt.remove.assert_called_once_with(self.job['info_hash'])

    def test_upload_failure_keeps_local_file(self):
        self.drive.upload.side_effect = IntegrationError('MD5 mismatch')
        with self.assertRaises(IntegrationError):
            self.upload()
        self.worker.release_completed()
        self.assertTrue(self.local.exists())
        self.qbt.remove.assert_not_called()

    def test_shared_task_prevents_cleanup(self):
        preview = self.jobs.preview(MAGNET)
        self.jobs.finish_preview(preview, 'ready', 'Sample', [self.file])
        self.upload()
        queued = self.jobs.submit(preview_id=preview['id'], selection=[0], destination='drive')
        self.worker.release_completed()
        self.assertTrue(self.local.exists())
        self.jobs.advance(queued, state='completed')
        phone = self.jobs.submit(preview_id=preview['id'], selection=[0], destination='phone')
        self.jobs.advance(phone, state='completed')
        self.worker.release_completed()
        self.assertTrue(self.local.exists())
        self.qbt.remove.assert_not_called()

    def test_failed_cleanup_is_retried_without_losing_completion(self):
        self.upload()
        self.qbt.remove.side_effect = IntegrationError('temporary Web UI error')
        self.worker.release_completed()
        result = self.jobs.get(self.job['id'])
        self.assertEqual(result['state'], 'completed')
        self.assertGreater(result['cleanup_after'], time.time())
        self.assertTrue(self.local.exists())

    def test_foreign_torrent_path_is_not_removed(self):
        self.upload()
        self.qbt.torrent.return_value = {'save_path': str(self.downloads / 'different-resource')}
        self.worker.release_completed()
        self.assertTrue(self.local.exists())
        self.qbt.remove.assert_not_called()

    def test_existing_completed_jobs_remain_out_of_cleanup_after_migration(self):
        self.jobs.advance(self.job, state='completed', uploaded_files=1, files=json.dumps([self.verified]))
        with self.jobs.connect() as db:
            db.execute('ALTER TABLE jobs DROP COLUMN cleanup_after')
        upgraded = Jobs(self.jobs.path)
        self.assertIsNone(upgraded.get(self.job['id'])['cleanup_after'])
        self.assertEqual(upgraded.pending_cleanup(), [])
        self.assertTrue(self.local.exists())


if __name__ == '__main__':
    unittest.main()
