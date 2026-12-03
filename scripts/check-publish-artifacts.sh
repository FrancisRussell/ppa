#!/bin/bash
# Checks that a build job's output only contains packages belonging to the
# recipe being published: every .deb must be a binary package declared in the
# recipe's debian/control (or its -dbgsym), and every .dsc and .tar.* must
# belong to its source package.
# Usage: check-publish-artifacts.sh <package> <deb-dir>
set -euo pipefail

PACKAGE=${1?package required}
DEB_DIR=${2?deb directory required}
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
CONTROL="$SCRIPT_DIR/../packages/$PACKAGE/recipe/files/debian/control"

SOURCE=$(grep-dctrl -n -s Source '' "$CONTROL")
BINARIES=$(grep-dctrl -n -s Package '' "$CONTROL")

failed=false
while IFS= read -r -d '' file; do
  name=$(basename "$file")
  if [ ! -f "$file" ] || [ -L "$file" ]; then
    echo "$name: not a regular file" >&2
    failed=true
    continue
  fi
  case "$name" in
    *.deb)
      pkg=$(dpkg-deb -f "$file" Package)
      if ! grep -qxF -e "$pkg" -e "${pkg%-dbgsym}" <<<"$BINARIES"; then
        echo "$name: package '$pkg' is not declared in $CONTROL" >&2
        failed=true
      fi
      ;;
    *.dsc)
      if [ "$(grep-dctrl -n -s Source '' "$file")" != "$SOURCE" ]; then
        echo "$name: not from source package '$SOURCE'" >&2
        failed=true
      fi
      ;;
    *.tar.*)
      if [[ $name != "$SOURCE"_* ]]; then
        echo "$name: not named after source package '$SOURCE'" >&2
        failed=true
      fi
      ;;
  esac
done < <(find "$DEB_DIR" -mindepth 1 -maxdepth 1 -print0)

[ "$failed" = false ]
