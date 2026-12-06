import runpy
import tempfile
import unittest
from contextlib import redirect_stderr
from io import StringIO
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import URLError


class LaptopBackupCheckTest(unittest.TestCase):
    def setUp(self):
        script = Path(__file__).resolve().parents[1] / "files" / "laptop-backup-check.py"
        self.main = runpy.run_path(str(script))["main"]
        self.checker = self.main.__globals__
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.metrics = Path(directory) / "laptop_backup.prom"
        self.checker["METRICS_FILE"] = self.metrics

    def test_uses_latest_snapshot_upload_across_pages(self):
        responses = [
            {
                "apiInfo": {"storageApi": {"apiUrl": "https://example.test"}},
                "authorizationToken": "test-token",
                "accountId": "acct",
            },
            {"buckets": [{"bucketId": "test-bucket"}]},
            {
                "files": [{"action": "upload", "uploadTimestamp": 1320000}],
                "nextFileName": "laptop/snapshots/next",
            },
            {
                "files": [
                    {"action": "upload", "uploadTimestamp": 1130000},
                    {"action": "folder"},
                ],
                "nextFileName": None,
            },
        ]
        get_json = Mock(side_effect=responses)
        with (
            patch.dict("os.environ", B2_ACCOUNT_ID="test", B2_ACCOUNT_KEY="key"),
            patch.dict(self.checker, get_json=get_json),
        ):
            self.assertEqual(self.main("backups", "laptop"), 0)

        self.assertEqual(get_json.call_args.kwargs["prefix"], "laptop/snapshots/")
        self.assertEqual(get_json.call_args.kwargs["startFileName"], "laptop/snapshots/next")
        self.assertIn(
            "laptop_backup_last_snapshot_timestamp_seconds 1320\n", self.metrics.read_text()
        )

    def test_missing_snapshot_publishes_zero(self):
        with patch.dict(self.checker, latest_snapshot=lambda *args: 0):
            self.assertEqual(self.main("backups", "laptop"), 0)
        self.assertTrue(self.metrics.read_text().endswith(" 0\n"))

    def test_b2_failure_preserves_last_observed_timestamp(self):
        self.metrics.write_text("previous observation\n")

        def unavailable(*args):
            raise URLError("B2 offline")

        with patch.dict(self.checker, latest_snapshot=unavailable), redirect_stderr(StringIO()):
            self.assertEqual(self.main("backups", "laptop"), 1)
        self.assertEqual(self.metrics.read_text(), "previous observation\n")
