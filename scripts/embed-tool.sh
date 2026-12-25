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
# The tool's licence ships with the binary. dolt's file also holds those of the libraries in it.
case "$NAME" in
  bd) LICENSE=LICENSE ;;
  dolt) LICENSE=LICENSES ;;
esac
LICENSES_DIR="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Licenses"
mkdir -p "$LICENSES_DIR"
install -m 0644 "${SRCROOT}/Vendor/$NAME/$LICENSE" "$LICENSES_DIR/$NAME-$LICENSE.txt"
if [ "$NAME" = bd ]; then
  # Unlike dolt, bd comes without the licences of its libraries.
  LIBRARIES="${SRCROOT}/Resources/Licenses/bd-libraries-LICENSES.txt"
  VERSION="$(sed -n 's/^BD_VERSION="\(.*\)"/\1/p' "${SRCROOT}/scripts/fetch-bd.sh")"
  if ! head -1 "$LIBRARIES" | grep -qF " bd $VERSION,"; then
    echo "error: $LIBRARIES is not for bd $VERSION. Run scripts/collect-bd-licenses.sh" >&2; exit 1
  fi
  install -m 0644 "$LIBRARIES" "$LICENSES_DIR/"
fi
