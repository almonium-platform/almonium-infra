#!/usr/bin/python3
"""Publish the upload time of the latest laptop restic snapshot from B2 metadata."""

import base64
import json
import os
import sys
from pathlib import Path
from urllib.error import URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

B2_AUTHORIZE = "https://api.backblazeb2.com/b2api/v4/b2_authorize_account"
METRICS_FILE = Path("/var/lib/node-exporter-textfile/laptop_backup.prom")


def get_json(url, authorization, **query):
    if query:
        url += "?" + urlencode(query)
    request = Request(url, headers={"Authorization": authorization})
    with urlopen(request, timeout=10) as response:
        return json.load(response)


def latest_snapshot(bucket, repository_prefix):
    credentials = f"{os.environ['B2_ACCOUNT_ID']}:{os.environ['B2_ACCOUNT_KEY']}"
    encoded = base64.b64encode(credentials.encode()).decode()
    account = get_json(B2_AUTHORIZE, f"Basic {encoded}")
    api = account["apiInfo"]["storageApi"]["apiUrl"] + "/b2api/v4/"
    token = account["authorizationToken"]
    buckets = get_json(
        api + "b2_list_buckets", token, accountId=account["accountId"], bucketName=bucket
    )["buckets"]
    if not buckets:
        raise ValueError(f"B2 bucket {bucket} was not found")

    query = {
        "bucketId": buckets[0]["bucketId"],
        "prefix": f"{repository_prefix}/snapshots/",
    }
    latest = 0
    while True:
        page = get_json(api + "b2_list_file_names", token, **query)
        for entry in page["files"]:
            if entry["action"] == "upload":
                latest = max(latest, int(entry["uploadTimestamp"]) // 1000)
        if not page["nextFileName"]:
            return latest
        query["startFileName"] = page["nextFileName"]


def main(bucket, repository_prefix):
    try:
        timestamp = latest_snapshot(bucket, repository_prefix)
    except (URLError, TimeoutError, ValueError, KeyError) as error:
        print(f"Laptop backup check failed: {error}", file=sys.stderr)
        return 1

    pending = METRICS_FILE.with_suffix(".tmp")
    pending.write_text(
        "# HELP laptop_backup_last_snapshot_timestamp_seconds B2 upload time of the latest laptop snapshot.\n"
        "# TYPE laptop_backup_last_snapshot_timestamp_seconds gauge\n"
        f"laptop_backup_last_snapshot_timestamp_seconds {timestamp}\n"
    )
    pending.replace(METRICS_FILE)
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
