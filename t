#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
app="$root/build/turbofire"

make -C "$root" app

exec "$app" "$@"
