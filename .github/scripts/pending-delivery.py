"""Only hint at past shipments. The writer revalidates before using them."""

from collections import defaultdict
from functools import lru_cache
import json
import os
import re
from urllib.request import urlopen


@lru_cache
def get(path):
    with urlopen(f"https://api.github.com/repos/treyturner/docker-xeRAbora/{path}", timeout=15) as r:
        return json.load(r)


def pages(path, key):
    page = 1
    while True:
        rows = get(f"{path}?per_page=100&page={page}")[key]
        yield from rows
        if len(rows) < 100:
            return
        page += 1


def owner(item, role, attempt=None):
    """Bind to a completed step's job window, not just an artifact name."""
    source = item["workflow_run"]
    run = get(f"actions/runs/{source['id']}")
    if (run["head_branch"] != "main" or run["head_sha"] != source["head_sha"]
            or (run["workflow_id"], run["event"]) not in (
                (434127384, "push"), (434127385, "schedule"), (434127385, "workflow_dispatch"))):
        return None
    if run["status"] != "completed":
        return "active"
    prefix = f"actions/runs/{source['id']}"
    if attempt is not None:
        prefix += f"/attempts/{attempt}"
    for job in pages(prefix + "/jobs", "jobs"):
        if (job["name"].endswith(" / " + role) and job["started_at"] and job["completed_at"]
                and job["started_at"] <= item["created_at"] <= job["completed_at"]):
            return job["conclusion"]
    return None


def select(rows, requested):
    ready, receipts = {}, defaultdict(list)
    for item in rows:
        source = item.get("workflow_run") or {}
        if (source.get("head_branch") != "main" or source.get("head_repository_id") != 1475998998
                or item["expired"]):
            continue
        match = re.fullmatch(r"xerabora-(ready|delivered|blocked)-(v[0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)-([0-9]+)", item["name"])
        if not match:
            continue
        kind, tag, run, attempt = match.groups()
        key = (tag, int(run), int(attempt))
        if kind != "ready":
            receipts[key].append((kind, item))
        elif source["id"] == key[1]:
            ready[key] = item

    # One paginated run listing avoids per-release calls for successful runs.
    if not ready:
        return [], False
    runs = {}
    wanted = {key[1] for key in ready}
    for run in pages("actions/runs", "workflow_runs"):
        if run["id"] in wanted:
            runs[run["id"]] = run
            if len(runs) == len(wanted):
                break
    pending = defaultdict(list)
    known = False
    for key, item in ready.items():
        tag = key[0]
        run = runs.get(key[1])
        if not run or run["workflow_id"] not in (434127384, 434127385):
            continue
        if tag != requested and (run["status"] != "completed" or run["conclusion"] == "success"):
            continue
        origin = owner(item, "qualify", key[2])
        if origin not in ("success", "active"):
            continue
        known |= requested == tag
        if origin == "active" or run["conclusion"] == "success":
            continue
        if any(owner(receipt, "deliver") in ("active", "success" if kind == "delivered" else "failure")
               for kind, receipt in receipts[key]):
            continue
        pending[tag].append(str(item["id"]))

    result = []
    for tag, ids in pending.items():
        if len(ids) == 1:
            result.append(ids[0])
        else:
            print(f"::warning::Ambiguous retained shipments for {tag}. Skipping this version.")
    return result, known


if __name__ == "__main__":
    requested = os.environ["REQUESTED"]
    try:
        pending, known = select(pages("actions/artifacts", "artifacts"), requested)
    except (OSError, ValueError, KeyError):
        if requested:
            raise  # Do not rebuild an explicit backfill when discovery is unavailable.
        print("::warning::Delivery history unavailable. Continuing the normal release check.")
        pending, known = [], False
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("pending=" + json.dumps(pending), file=output)
        print("known=" + str(known).lower(), file=output)
