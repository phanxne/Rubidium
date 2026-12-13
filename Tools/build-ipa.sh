#!/usr/bin/env bash
#
# Builds an unsigned Rubidium IPA from the current checkout.
#
#   Tools/build-ipa.sh            # writes build/release/Rubidium-<version>.ipa
#
# Run ./bootstrap.sh first. The IPA is left unsigned on purpose: whoever installs
# it signs it with their own certificate, the same way Rubidium signs other apps.
#
# Releases are built from their tag by .github/workflows/release.yml, which runs
# this script.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="build/release"
ARCHIVE="$OUT/Rubidium.xcarchive"

log() { printf '\033[0;34m==>\033[0m %s\n' "$1"; }
die() { printf '\033[0;31m[x]\033[0m %s\n' "$1" >&2; exit 1; }

[[ -f Vendor/zsign/src/zsign.cpp ]] || die "zsign is missing. Run ./bootstrap.sh first."
[[ -d Vendor/OpenSSL/OpenSSL.xcframework ]] || die "OpenSSL is missing. Run ./bootstrap.sh first."
[[ -d Rubidium.xcodeproj ]] || xcodegen generate

rm -rf "$OUT"
mkdir -p "$OUT"

log "Archiving the Release build without signing it..."
xcodebuild archive \
  -project Rubidium.xcodeproj \
  -scheme Rubidium \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  -quiet

APP="$ARCHIVE/Products/Applications/Rubidium.app"
[[ -x "$APP/Rubidium" ]] || die "The archive has no Rubidium.app."
[[ -f "$APP/Frameworks/OpenSSL.framework/OpenSSL" ]] || die "OpenSSL.framework was not embedded."
lipo -archs "$APP/Rubidium" | grep -qw arm64 || die "The binary is not built for arm64."

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Info.plist")"
IPA="$OUT/Rubidium-$VERSION.ipa"

log "Packaging $IPA..."
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/Rubidium.app"
(cd "$STAGE" && zip -qry -X "$ROOT/$IPA" Payload)

# The workflow reads these to name the release and check it against the tag.
printf '%s\n' "$VERSION" > "$OUT/version"
(cd "$OUT" && shasum -a 256 "Rubidium-$VERSION.ipa" > "Rubidium-$VERSION.ipa.sha256")

# The repository is public and so is the IPA. Paths from the build machine
# name the person who built it. (grep without -q, so strings is never cut off
# mid-pipe, which pipefail would report as a failure.)
if strings -a "$APP/Rubidium" | grep -F "$ROOT" >/dev/null; then
  die "The binary contains paths from this machine ($ROOT). Check -fmacro-prefix-map in project.yml."
fi

log "Done: $IPA ($(du -h "$IPA" | cut -f1))"
cat "$OUT/Rubidium-$VERSION.ipa.sha256"
