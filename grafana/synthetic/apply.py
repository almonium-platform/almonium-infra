"""Create or update just the production browser check via Grafana's Synthetic Monitoring proxy."""
import base64
import json
import os
from pathlib import Path
from urllib.request import Request, urlopen

ROOT = "https://almonium.grafana.net/api/datasources/proxy/uid/dg1nb0xt1d1xcc/sm/"
JOB = "Web browser prod"


def api(path, body=None):
    request = Request(ROOT + path, data=json.dumps(body).encode() if body else None, headers={
        "Authorization": "Bearer " + os.environ["GRAFANA_TOKEN"],
        "Content-Type": "application/json",
    })
    with urlopen(request, timeout=30) as response:
        return json.load(response)


def apply():
    probe, = (p for p in api("probe/list") if p["public"] and p["name"] == "Frankfurt")
    if probe["capabilities"]["disableBrowserChecks"]:
        raise RuntimeError("Frankfurt cannot run browser checks")
    script = Path(__file__).with_name("frontend.js").read_bytes()
    desired = {
        "job": JOB,
        "target": "https://almonium.com/",
        "enabled": True,
        "probes": [probe["id"]],
        "frequency": 300000,
        "timeout": 55000,
        "labels": [{"name": "env", "value": "prod"}],
        "basicMetricsOnly": True,
        "alertSensitivity": "none",
        "channels": {"k6": {"id": "v2"}},
        "settings": {"browser": {"script": base64.b64encode(script).decode()}},
    }
    matches = [item for item in api("check/list") if item["job"] == JOB]
    if not matches:
        result = api("check/add", desired)
    else:
        current, = matches
        if "browser" not in current["settings"] or current["target"] != desired["target"]:
            raise RuntimeError("Another check already uses this job name")
        # The API expands the selected k6 channel into a version manifest.
        channel = current.get("channels", {}).get("k6") or {}
        if channel.get("id") == desired["channels"]["k6"]["id"] and all(
            current.get(k) == v for k, v in desired.items() if k != "channels"
        ):
            print("Already configured", JOB, current["id"])
            return
        result = api("check/update", {**current, **desired})
    print("Configured", JOB, result["id"])


if __name__ == "__main__":
    apply()
