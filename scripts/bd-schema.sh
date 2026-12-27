#!/bin/sh
# Prints the number of the schema that Vendor/bd/bd writes. The app edits only projects at that schema.
set -eu
BD="$(cd "$(dirname "$0")/.." && pwd)/Vendor/bd/bd"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/home" "$TMP/cwd"
# bd writes settings and a usage-metrics queue into HOME and looks for a beads workspace around the current directory:
# give it empty ones and metrics off, so that this touches nothing of the caller's.
(cd "$TMP/cwd" && env -i HOME="$TMP/home" PATH=/usr/bin:/bin BD_DISABLE_METRICS=1 DO_NOT_TRACK=1 "$BD" version --json) > "$TMP/version"
SCHEMA="$(sed -n 's/.*"latest_schema_migration": *\([0-9][0-9]*\).*/\1/p' "$TMP/version")"
[ -n "$SCHEMA" ] || { echo "bd doesn't report its schema: $(cat "$TMP/version")" >&2; exit 1; }
echo "$SCHEMA"
