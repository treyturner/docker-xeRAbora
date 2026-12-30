#!/usr/bin/env bash
set -euo pipefail

image=$1
platform=$2
version=${3#v}
temp_dir=$(mktemp -d)
container=

cleanup() {
  if [ -n "$container" ]; then
    docker logs "$container"
    docker rm -f "$container" >/dev/null
  fi
  rm -rf "$temp_dir"
}
trap cleanup EXIT

mismatch() {
  printf 'Smoke assertion failed: %s\n' "$1" >&2
  if [[ -n ${CONTAINER_ASSERTION_FILE:-} ]]; then
    echo assertion > "$CONTAINER_ASSERTION_FILE"
  fi
  exit 1
}

help_output=$(docker run --rm --platform "$platform" "$image" --help)
[[ "$help_output" == "xerabora $version "* ]] || mismatch 'CLI version'
uid=$(docker run --rm --platform "$platform" --entrypoint id "$image" -u)
[[ "$uid" == 10001 ]] || mismatch 'default UID'

# Run as the caller so the test can inspect and clean up the host bind.
mkdir "$temp_dir/config"
container=$(docker run -d --platform "$platform" \
  --user "$(id -u):$(id -g)" \
  --mount "type=bind,source=$temp_dir/config,target=/config" \
  --env XERABORA_BIND=0.0.0.0 --env XERABORA_UI_PORT=28280 --env XERABORA_UDP_PORT=28194 \
  --publish 127.0.0.1::28280/tcp --publish 127.0.0.1::28194/udp \
  --health-interval 1s --health-start-period 0s "$image")

for ((attempt=0; attempt<20; attempt++)); do
  if [[ "$(docker inspect --format '{{.State.Health.Status}}' "$container")" == healthy ]]; then
    break
  fi
  sleep 1
done
[[ "$(docker inspect --format '{{.State.Health.Status}}' "$container")" == healthy ]]

http_address=$(docker port "$container" 28280/tcp)
udp_address=$(docker port "$container" 28194/udp)
curl -fsS --max-time 5 "http://$http_address/" -o "$temp_dir/page.html"
grep -Fq '<title>xerabora</title>' "$temp_dir/page.html"
state=$(curl -fsS --max-time 5 "http://$http_address/state")
matches=$(jq --arg version "$version" '.version | strings | . == $version' <<<"$state")
if [[ "$matches" == false ]]; then mismatch 'HTTP state version'; fi
[[ "$matches" == true ]]

python3 - "${udp_address##*:}" "$version" <<'PY'
import os
import socket
import sys

with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as console:
    console.settimeout(5)
    console.connect(("127.0.0.1", int(sys.argv[1])))
    console.send(b"RAP1 0.0.0.0 0")
    reply = console.recv(1024).rstrip(b" ")
    expected = f"RAO1 OK xerabora/{sys.argv[2]}".encode()
    if reply not in (expected, expected + b" changes"):
        if marker := os.environ.get("CONTAINER_ASSERTION_FILE"):
            with open(marker, "w") as output:
                print("assertion", file=output)
        sys.exit("Smoke assertion failed: UDP protocol reply")
PY

test -s "$temp_dir/config/xerabora/xerabora.log"
docker stop --timeout 10 "$container" >/dev/null
[[ "$(docker inspect --format '{{.State.ExitCode}}' "$container")" == 0 ]]
