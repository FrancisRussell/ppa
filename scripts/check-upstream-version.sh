#!/bin/bash
# Exits non-zero unless the argument is a valid Debian upstream version. The
# version comes from upstream source, and workflows substitute it into shell
# scripts, so this check also keeps shell metacharacters out of it.
# Usage: check-upstream-version.sh <version>
VERSION=${1?version required}

# A bash regex match covers the whole string; grep would accept a multi-line
# value if any one line matched.
if ! [[ $VERSION =~ ^[0-9]+(\.[0-9]+)*(-[0-9A-Za-z.]+)?(\+[0-9A-Za-z.]+)?$ ]]; then
  echo "Invalid Debian upstream version: $VERSION" >&2
  exit 1
fi
