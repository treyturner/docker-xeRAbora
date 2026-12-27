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

help_output=$(docker run --rm --platform "$platform" "$image" --help)
[[ "$help_output" == "xerabora $version "* ]]
[[ "$(docker run --rm --platform "$platform" --entrypoint id "$image" -u)" == 10001 ]]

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
curl -fsS --max-time 5 "http://$http_address/state" | jq -e --arg version "$version" '.version == $version'

python3 - "${udp_address##*:}" "$version" <<'PY'
import socket
import sys

with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as console:
    console.settimeout(5)
    console.sendto(b"RAP1 0.0.0.0 0", ("127.0.0.1", int(sys.argv[1])))
    reply = console.recv(1024).rstrip(b" ")
    expected = f"RAO1 OK xerabora/{sys.argv[2]}".encode()
    assert reply in (expected, expected + b" changes"), reply
PY

test -s "$temp_dir/config/xerabora/xerabora.log"
docker stop --timeout 10 "$container" >/dev/null
[[ "$(docker inspect --format '{{.State.ExitCode}}' "$container")" == 0 ]]
