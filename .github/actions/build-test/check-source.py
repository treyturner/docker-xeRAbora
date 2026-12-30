#!/usr/bin/env python3
"""Detect incompatible release layouts without making the GitHub API a build dependency."""

import json
import os
import re
import sys
from http.client import HTTPException
from urllib.request import urlopen


def missing_inputs(tree):
    # Only a complete tree can prove absence. These paths are consumed by
    # git submodule update and the license copies in the Dockerfile.
    if not isinstance(tree, dict) or tree.get("truncated") is not False:
        return []
    if not isinstance(tree.get("sha"), str) or not re.fullmatch("[0-9a-f]{40}", tree["sha"]):
        return []
    entries = tree.get("tree")
    if not isinstance(entries, list) or not entries or not all(
        isinstance(e, dict) and e.get("type") in ("blob", "tree", "commit")
        and isinstance(e.get("path"), str) and e["path"] for e in entries
    ):
        return []
    paths = {entry["path"] for entry in entries}
    missing = sorted({"client/LICENSE", "third_party/rcheevos"} - paths)
    if not any(re.fullmatch(r"client/ui/vendor/LICENSE\.[^/]*", p) for p in paths):
        missing.append("client/ui/vendor/LICENSE.*")
    return missing


def main(tag):
    url = f"https://api.github.com/repos/hacan359/xerabora/git/trees/refs/tags/{tag}?recursive=1"
    try:
        with urlopen(url, timeout=5) as response:
            missing = missing_inputs(json.load(response))
    except (OSError, HTTPException, ValueError):
        print("Release tree unavailable. Continuing with the normal build.", file=sys.stderr)
        return
    if missing:
        print(f"{tag} lacks required Dockerfile inputs: {', '.join(missing)}", file=sys.stderr)
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            print("incompatible=true", file=output)
        sys.exit(1)


if __name__ == "__main__":
    main(sys.argv[1])
