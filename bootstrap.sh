#!/usr/bin/env bash
#
# Rubidium bootstrap
#
# Fetches the two external dependencies that are deliberately NOT checked in:
#   1. zsign  (github.com/zhlynn/zsign, MIT)  -> Vendor/zsign      [git submodule]
#   2. OpenSSL xcframework                     -> Vendor/OpenSSL    [binary release]
#
# Then generates Rubidium.xcodeproj with XcodeGen.
#
# Usage:  ./bootstrap.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

# Pin these. Bumping them is a deliberate act, not a side effect of running bootstrap.
OPENSSL_VERSION="3.3.2000"
OPENSSL_URL="https://github.com/krzyzanowskim/OpenSSL/releases/download/${OPENSSL_VERSION}/OpenSSL.xcframework.zip"
ZSIGN_URL="https://github.com/zhlynn/zsign.git"
ZSIGN_REF="master"

log()  { printf '\033[0;34m==>\033[0m %s\n' "$1"; }
warn() { printf '\033[0;33m[!]\033[0m %s\n' "$1"; }
die()  { printf '\033[0;31m[x]\033[0m %s\n' "$1" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------
[[ "$(uname -s)" == "Darwin" ]] || die "Rubidium can only be built on macOS."
command -v git >/dev/null      || die "git not found."
command -v curl >/dev/null     || die "curl not found."
command -v unzip >/dev/null    || die "unzip not found."

if ! command -v xcodegen >/dev/null; then
  die "xcodegen not found. Install it with:  brew install xcodegen"
fi

# ---------------------------------------------------------------------------
# 1. zsign
# ---------------------------------------------------------------------------
if [[ -f Vendor/zsign/src/zsign.cpp ]]; then
  log "zsign already present, skipping."
else
  log "Fetching zsign..."
  mkdir -p Vendor
  if [[ -n "${CI:-}" ]]; then
    # CI checkouts are shallow and detached, and a submodule added there would
    # only dirty the working tree for one build. A plain clone is what CI wants.
    log "CI detected - cloning zsign directly."
    git clone --depth 1 --branch "$ZSIGN_REF" "$ZSIGN_URL" Vendor/zsign
  elif [[ -d .git ]]; then
    # Proper submodule when we are inside a git repo.
    if [[ ! -e .gitmodules ]] || ! grep -q 'Vendor/zsign' .gitmodules 2>/dev/null; then
      git submodule add -b "$ZSIGN_REF" "$ZSIGN_URL" Vendor/zsign
    fi
    git submodule update --init --recursive Vendor/zsign
  else
    warn "Not a git repository - doing a plain clone instead of a submodule."
    git clone --depth 1 --branch "$ZSIGN_REF" "$ZSIGN_URL" Vendor/zsign
  fi
fi

[[ -f Vendor/zsign/src/zsign.cpp ]] \
  || die "zsign checkout looks wrong: Vendor/zsign/src/zsign.cpp is missing."

# ---------------------------------------------------------------------------
# 2. OpenSSL xcframework
# ---------------------------------------------------------------------------
if [[ -d Vendor/OpenSSL/OpenSSL.xcframework ]]; then
  log "OpenSSL.xcframework already present, skipping."
else
  log "Downloading OpenSSL ${OPENSSL_VERSION} xcframework..."
  mkdir -p Vendor/OpenSSL
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL "$OPENSSL_URL" -o "$tmp/OpenSSL.xcframework.zip" \
    || die "Download failed. Check that ${OPENSSL_VERSION} is still a valid release tag."
  unzip -q "$tmp/OpenSSL.xcframework.zip" -d "$tmp"
  # The archive may or may not nest the xcframework one level deep.
  found="$(find "$tmp" -maxdepth 3 -name 'OpenSSL.xcframework' -type d | head -n1)"
  [[ -n "$found" ]] || die "OpenSSL.xcframework not found inside the downloaded archive."
  mv "$found" Vendor/OpenSSL/
fi

# Sanity-check the two slices project.yml points its header search paths at.
for slice in ios-arm64 ios-arm64_x86_64-simulator; do
  [[ -d "Vendor/OpenSSL/OpenSSL.xcframework/$slice/Headers/openssl" ]] || {
    warn "Expected slice '$slice' with Headers/openssl not found."
    warn "Slices actually present:"
    ls -1 Vendor/OpenSSL/OpenSSL.xcframework | sed 's/^/      /'
    warn "You will need to update HEADER_SEARCH_PATHS in project.yml to match."
  }
done

# ---------------------------------------------------------------------------
# 3. Generate the Xcode project
# ---------------------------------------------------------------------------
log "Generating Rubidium.xcodeproj..."
xcodegen generate

log "Done."
echo
echo "  Next:  open Rubidium.xcodeproj"
echo
echo "  Set your development team on the Rubidium target before building to a device."
echo "  Rubidium signs OTHER apps with the certificate you import into it; Xcode still"
echo "  needs its own signing identity to install Rubidium itself. These are unrelated."
echo
