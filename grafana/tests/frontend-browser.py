"""Check browser provisioning without creating checks or sending any requests."""
import base64
from copy import deepcopy
from pathlib import Path
import runpy
import unittest
from unittest.mock import Mock, patch

source = Path(__file__).resolve().parents[1] / "synthetic"
apply = runpy.run_path(str(source / "apply.py"))["apply"]


def provision(existing):
    probe = {"name": "Frankfurt", "public": True, "id": 14, "capabilities": {"disableBrowserChecks": False}}
    api = Mock(side_effect=[[probe], existing, {"id": 42}])
    with patch.dict(apply.__globals__, api=api):
        apply()
    return api.call_args_list


class BrowserCheck(unittest.TestCase):
    def test_schedule_and_update(self):
        path, check = provision([])[-1].args
        self.assertEqual(path, "check/add")
        self.assertEqual(check["probes"], [14])
        self.assertEqual(check["frequency"], 300000)
        self.assertLess(check["timeout"], 60000)
        self.assertTrue(check["enabled"])
        self.assertEqual(check["labels"], [{"name": "env", "value": "prod"}])
        self.assertEqual(base64.b64decode(check["settings"]["browser"]["script"]),
                         (source / "frontend.js").read_bytes())

        saved = deepcopy(check)
        saved["id"] = 42
        saved["channels"]["k6"]["name"] = "v2.x"
        self.assertEqual(len(provision([saved])), 2)
        saved["enabled"] = False
        path, update = provision([saved])[-1].args
        self.assertEqual(path, "check/update")
        self.assertEqual(update["id"], 42)
        self.assertTrue(update["enabled"])

    def test_never_replace_an_unrelated_job(self):
        with self.assertRaises(RuntimeError):
            provision([{"job": "Web browser prod", "settings": {"http": {}}}])


if __name__ == "__main__":
    unittest.main()
