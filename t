#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
app="$root/build/TurboFire.app"

make -C "$root" app

exec open "$app" --args "$@"
