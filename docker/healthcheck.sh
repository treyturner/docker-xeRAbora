#!/bin/sh
set -eu

host=$XERABORA_BIND
if [ "$host" = 0.0.0.0 ]; then
    host=127.0.0.1
fi

state=$(curl --fail --silent --show-error --max-time 3 --noproxy '*' \
    "http://${host}:${XERABORA_UI_PORT}/state")
printf '%s\n' "$state" | grep -Fq '"version":"'
