#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
app="$root/build/turbofire"

if [ ! -x "$app" ]; then
    printf '%s\n' 'Run make app to build TurboFire.' >&2
    exit 1
fi

exec "$app" "$@"
