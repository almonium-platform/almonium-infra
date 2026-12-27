"""Evaluate the stored warning with Grafana's query API without firing an alert."""
import json
import os
from pathlib import Path
import time
from urllib.request import Request, urlopen

group = json.loads((Path(__file__).resolve().parents[1] / "alerting/rules-warning.json").read_text())
rule = next(r for r in group["rules"] if r["uid"] == "alm-web-startup-failures")
assert rule["labels"]["severity"] == "warning"
assert rule["execErrState"] == "KeepLast"
assert rule["noDataState"] == "OK"


def evaluate(failures, starts):
    counts = {"A": ("SCRIPT|ERROR", failures), "B": ("OK|SCRIPT|ERROR", starts)}
    queries = []
    for item in rule["data"]:
        model = item["model"].copy()
        uid = item["datasourceUid"]
        if uid == "grafanacloud-logs":
            query = model["expr"]
            assert 'env="prod"' in query and '[15m]' in query
            metrics, count = counts[item["refId"]]
            assert f'metric=~"BOOT_({metrics})"' in query
            # Loki evaluates a constant without ingesting artificial production traffic.
            model["expr"] = f"vector({count})"
        model["datasource"] = {"type": "loki" if uid == "grafanacloud-logs" else "__expr__", "uid": uid}
        queries.append(model)

    now = int(time.time() * 1000)
    request = Request(
        "https://almonium.grafana.net/api/ds/query",
        data=json.dumps({"from": str(now - 900000), "to": str(now), "queries": queries}).encode(),
        headers={"Authorization": "Bearer " + os.environ["GRAFANA_TOKEN"], "Content-Type": "application/json"},
    )
    with urlopen(request, timeout=25) as response:
        result = json.load(response)["results"][rule["condition"]]
    return result["frames"][0]["data"]["values"][-1][-1]


for failed, total, expected in [
    (0, 0, 0), (1, 1, 0), (2, 2, 0), (3, 3, 1),
    (3, 61, 0), (3, 60, 1), (5, 100, 1), (9, 1000, 0),
]:
    actual = evaluate(failed, total)
    assert actual == expected, (failed, total, expected, actual)
    print(f"{failed}/{total} passed")
