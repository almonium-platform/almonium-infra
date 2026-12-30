import json
import runpy
import subprocess
import unittest
from pathlib import Path
from unittest.mock import Mock, call, patch

release = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/release"))
scope = release["guard"].__globals__
SHA = "a" * 40


class ReleaseTests(unittest.TestCase):
    def test_stream_checks_both_processes(self):
        release["stream"](["printf", "archive"], ["grep", "-qx", "archive"])
        for source, destination in [(["false"], ["true"]), (["true"], ["false"])]:
            with self.assertRaises(subprocess.CalledProcessError):
                release["stream"](source, destination)

    def test_transfer_pins_the_config_digest_from_the_export(self):
        entry = {"Config": "blobs/sha256/" + "b" * 64}
        self.assertEqual(release["config_id"](json.dumps([entry])), "sha256:" + "b" * 64)
        for invalid in [[], [entry, entry], [{"Config": "blobs/sha256/bad"}]]:
            with self.assertRaises(RuntimeError):
                release["config_id"](json.dumps(invalid))

    def test_changed_branch_stops_before_cancellation(self):
        with patch.dict(scope, git=Mock(return_value="b" * 40), read=Mock()):
            with self.assertRaisesRegex(RuntimeError, "advanced"):
                release["guard"]("be", SHA, cancel=True)
            scope["read"].assert_not_called()

    def test_never_cancel_manual_or_running_work(self):
        for event, status in [("workflow_dispatch", "queued"), ("push", "in_progress")]:
            row = json.dumps(dict(event=event, status=status, html_url="run"))
            with patch.dict(scope, git=Mock(return_value=SHA), read=Mock(return_value=row), run=Mock()):
                with self.assertRaisesRegex(RuntimeError, "Concurrent"):
                    release["guard"]("be", SHA, cancel=True)
                scope["run"].assert_not_called()

    def test_cancel_only_superseded_push_and_wait_for_clear_queue(self):
        job = dict(event="push", status="queued", head_branch="develop", head_sha="b" * 40,
                   path=".github/workflows/deploy-staging.yaml", id=123)
        rows = [json.dumps(job) + "\n" + json.dumps(dict(event="dynamic"))] + [""] * 9
        with patch.dict(scope, read=Mock(side_effect=rows), run=Mock(), git=Mock(return_value=SHA),
                        time=Mock()):
            release["guard"]("fe", SHA, cancel=True)
            scope["git"].assert_called_with("fe", "merge-base", "--is-ancestor", "b" * 40, SHA)
            scope["run"].assert_called_once_with(
                "gh", "api", "-X", "POST",
                "repos/almonium-platform/almonium-fe/actions/runs/123/cancel")
            scope["time"].sleep.assert_called_once()

    def test_staging_failure_stops_production_and_main_update(self):
        failure = subprocess.CalledProcessError(1, "ansible-playbook")
        with patch.dict(scope, guard=Mock(), transfer=Mock(return_value="id"),
                        deploy=Mock(side_effect=failure), git=Mock()):
            with self.assertRaises(subprocess.CalledProcessError):
                release["promote"]("fe", SHA)
            scope["deploy"].assert_called_once_with("fe", SHA, "staging", "id")
            scope["git"].assert_not_called()

    def test_backend_promotes_one_image_then_records_revision(self):
        with patch.dict(scope, guard=Mock(), run=Mock(), transfer=Mock(return_value="id"),
                        deploy=Mock(), git=Mock()):
            release["promote"]("be", SHA)
            scope["transfer"].assert_called_once_with(f"almonium-be:{SHA}")
            self.assertEqual(scope["deploy"].call_args_list, [
                call("be", SHA, "staging", "id"), call("be", SHA, "prod", "id")])
            scope["git"].assert_called_once_with("be", "push", "origin", f"{SHA}:refs/heads/main")


if __name__ == "__main__":
    unittest.main()
