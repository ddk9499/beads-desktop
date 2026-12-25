#!/bin/sh
# Xcode build phase: copy a pinned tool (Vendor/<name>/<name>) into Contents/Helpers and sign it
# with the app's identity + hardened runtime (required for notarization).
#
#   scripts/embed-tool.sh <dolt|bd>
set -eu
NAME="${1:?usage: embed-tool.sh <dolt|bd>}"
SRC="${SRCROOT}/Vendor/$NAME/$NAME"
if [ ! -x "$SRC" ]; then
  echo "error: $SRC missing. Run scripts/fetch-$NAME.sh" >&2; exit 1
fi
DEST_DIR="${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}/Helpers"
mkdir -p "$DEST_DIR"
install -m 0755 "$SRC" "$DEST_DIR/$NAME"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[ -z "$IDENTITY" ] && IDENTITY="-"
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$DEST_DIR/$NAME"
# bd is MIT-licensed: its notice ships with the binary.
if [ "$NAME" = bd ]; then
  LICENSES_DIR="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Licenses"
  mkdir -p "$LICENSES_DIR"
  install -m 0644 "${SRCROOT}/Vendor/bd/LICENSE" "$LICENSES_DIR/bd-LICENSE.txt"
fi
