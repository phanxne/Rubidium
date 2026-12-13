#!/usr/bin/env bash
#
# Prints the GitHub release notes for one version: how to install it, its
# section of CHANGELOG.md and the IPA's SHA-256.
#
#   Tools/release-notes.sh 0.1.0
#
# Fails if CHANGELOG.md has no section for the version, so a release can't go
# out with empty notes.

set -euo pipefail

VERSION="${1:?usage: Tools/release-notes.sh <version>}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECKSUM="$ROOT/build/release/Rubidium-$VERSION.ipa.sha256"

# Everything between "## [VERSION]" and the next "## [" heading.
SECTION="$(awk -v version="$VERSION" '
  index($0, "## [" version "]") == 1 { found = 1; next }
  found && /^## \[/ { exit }
  found && /^\[[^]]+\]: / { exit }
  found { print }
' "$ROOT/CHANGELOG.md")"

if [[ -z "${SECTION//[[:space:]]/}" ]]; then
  echo "CHANGELOG.md has no section for $VERSION." >&2
  exit 1
fi

cat <<EOF
The IPA is unsigned. Sign and install it with a sideloader you already have, such as AltStore, SideStore or Sideloadly. [Installing](https://github.com/phanxne/Rubidium#installing) in the README has the steps.
EOF

# Links in CHANGELOG.md are relative to the repository, which means nothing on
# the release page. Point them at the files as they were at this tag.
printf '%s\n' "$SECTION" | perl -pe \
  's#\]\((?!https?://|\#)([^)]+)\)#](https://github.com/phanxne/Rubidium/blob/v'"$VERSION"'/$1)#g'

if [[ -f "$CHECKSUM" ]]; then
  printf '\n### SHA-256\n\n```\n%s\n```\n' "$(cat "$CHECKSUM")"
fi
