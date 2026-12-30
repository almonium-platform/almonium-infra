import json
import runpy
import subprocess
import tempfile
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

    def test_verify_only_all_does_not_deploy_or_publish(self):
        lock_dir = self.enterContext(tempfile.TemporaryDirectory())
        with patch.dict(scope, read=Mock(return_value=lock_dir),
                        target=Mock(return_value=SHA), build=Mock(), studio=Mock(),
                        promote=Mock(), mobile=Mock()), patch("sys.argv", ["release", "all", "develop", "--verify-only"]):
            release["main"]()
            self.assertEqual(scope["build"].call_args_list, [
                call(app, SHA) for app in ("studio", "be", "fe", "mobile")])
            scope["mobile"].assert_called_once_with(SHA, True)
            scope["promote"].assert_not_called()
            scope["studio"].assert_not_called()

    def test_studio_preloads_both_other_hosts_and_verifies_production(self):
        with patch.dict(scope, guard=Mock(), transfer=Mock(return_value="id"), vault_args=Mock(return_value=[]),
                        run=Mock(), git=Mock(), verify_live=Mock()):
            release["studio"](SHA)
            scope["transfer"].assert_called_once_with(
                f"almonium-studio:{SHA}", ["almonium@and", "almonium@oci"])
            scope["guard"].assert_called_once_with("studio", SHA, cancel=True)
            self.assertIn("target_host=andromeda", scope["run"].call_args.args)
            scope["verify_live"].assert_called_once_with("studio", SHA, "prod", "id")
            scope["git"].assert_called_once_with("studio", "push", "origin", f"{SHA}:refs/heads/main")

    def test_mobile_needs_only_mismatched_or_missing_builds(self):
        with patch.dict(scope, eas=Mock(side_effect=[
                {"hash": "a"}, [{"fingerprint": {"hash": "a"}}], {"hash": "b"}, []])):
            self.assertEqual(release["mobile_platforms"]("work"), ["ios"])

    def test_mobile_update_uses_preview_and_never_moves_main(self):
        responses = [[{"status": "FINISHED", "id": "new"}],
                     [{"platform": os, "group": "one"} for os in ("ios", "android")]]
        with patch.dict(scope, eas=Mock(side_effect=responses), run=Mock(), guard=Mock(),
                        mobile_platforms=Mock(return_value=["ios"]), git=Mock(return_value="test")):
            release["mobile"](SHA, False)
            build, update = scope["eas"].call_args_list
            self.assertEqual(build.args[1:6], ("build", "--platform", "ios", "--profile", "preview"))
            self.assertEqual(update.args[1:6], ("update", "--channel", "develop", "--environment", "preview"))
            self.assertEqual(update.kwargs, {"APP_VARIANT": "staging", "EXPO_PUBLIC_GIT_SHA": SHA})
            self.assertEqual(scope["guard"].call_count, 2)
            scope["git"].assert_called_once_with("mobile", "log", "-1", "--format=%s", SHA)

    def test_mobile_native_failure_stops_update(self):
        with patch.dict(scope, eas=Mock(return_value=[{"status": "ERRORED"}]), run=Mock(),
                        guard=Mock(), mobile_platforms=Mock(return_value=["android"])):
            with self.assertRaisesRegex(RuntimeError, "Preview build failed"):
                release["mobile"](SHA, False)
            self.assertEqual(scope["eas"].call_count, 1)

    def test_mobile_rehearsal_only_exports(self):
        with patch.dict(scope, run=Mock(), guard=Mock(), eas=Mock(),
                        mobile_platforms=Mock(return_value=["android"])):
            release["mobile"](SHA, True)
            scope["eas"].assert_not_called()
            scope["guard"].assert_not_called()
            exports = [c.args for c in scope["run"].call_args_list if "export" in c.args]
            self.assertEqual([args[5] for args in exports], ["android", "ios"])


if __name__ == "__main__":
    unittest.main()
