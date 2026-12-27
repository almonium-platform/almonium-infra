"""Evaluate both startup warnings with Grafana's query API without firing an alert."""
import json
import os
from pathlib import Path
import time
from urllib.request import Request, urlopen

group = json.loads((Path(__file__).resolve().parents[1] / "alerting/rules-warning.json").read_text())
rules = {r["uid"]: r for r in group["rules"]}


def evaluate(rule, affected, starts):
    counts = {"A": affected, "B": starts}
    queries = []
    for item in rule["data"]:
        model = item["model"].copy()
        uid = item["datasourceUid"]
        if uid == "grafanacloud-logs":
            query = model["expr"]
            assert 'env="prod"' in query and '[15m]' in query
            ref = item["refId"]
            count = counts[ref]
            if rule["uid"] == "alm-web-slow-starts":
                assert 'metric=~"BOOT_(OK|TIMEOUT)"' in query
                assert (' | value >= 5000 |' in query) == (ref == "A")
            else:
                metrics = "SCRIPT|ERROR" if ref == "A" else "OK|SCRIPT|ERROR"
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


for uid, percent in [("alm-web-startup-failures", 5), ("alm-web-slow-starts", 20)]:
    rule = rules[uid]
    assert rule["labels"]["severity"] == "warning"
    assert rule["execErrState"] == "KeepLast"
    assert rule["noDataState"] == "OK"
    boundary = 300 // percent
    for affected, total, expected in [
        (0, 0, 0), (1, 1, 0), (2, 2, 0), (3, 3, 1), (3, 2, 0),
        (3, boundary + 1, 0), (3, boundary, 1), (percent, 100, 1), (9, 1000, 0),
    ]:
        actual = evaluate(rule, affected, total)
        assert actual == expected, (uid, affected, total, expected, actual)
        print(f"{uid} {affected}/{total} passed")
