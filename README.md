# Rubidium

On-device iOS app signer and installer. Import your own Apple Developer certificate,
re-sign `.ipa` files, and install them without a Mac.

Rubidium is sideloaded, not App Store distributed. It cannot install itself for the
first time — use Xcode or an existing AltStore/SideStore for the initial install.

---

## Status

**All four phases are implemented.** What works today:

- zsign vendored and bridged to Swift, with full log capture
- Certificate + provisioning profile import (`.p12`, PEM bundle or bare private
  key), Keychain storage, expiry dashboard
- Repositories: add AltStore/SideStore sources, browse and search apps across
  all of them, app detail with screenshots and version history, download into
  the Library
- Library: import an `.ipa` from Files or a repository, sign it, export the result
- On-device install over `itms-services://` with a local HTTPS server, plus a
  diagnostics screen that pinpoints which link in the chain is broken
- Installed tracking and re-sign & reinstall from the retained original
- Every signing option exposed, with global defaults, named presets and per-app
  overrides remembered across re-signs
- Tweak library: import `.dylib` or `.deb`, inject in a chosen order, swap
  CydiaSubstrate for ElleKit
- Entitlement viewer and diff, exportable signing logs, alternate app icons
- Appearance settings, storage management

**Before your first install**, set up Settings › Installation and run its
diagnostics. See [The install path](#the-install-path) below.

---

## Building

Requires **macOS** with Xcode. There is no Windows or Linux build.

```bash
brew install xcodegen
./bootstrap.sh
open Rubidium.xcodeproj
```

`bootstrap.sh` fetches the two dependencies that are deliberately not checked in
— [zsign](https://github.com/zhlynn/zsign) as a submodule and a prebuilt OpenSSL
xcframework — then generates the Xcode project.

Set your development team on the `Rubidium` target before building to a device.

> This is Xcode's own signing identity for installing Rubidium itself. It is
> unrelated to the certificate you import *into* Rubidium to sign other apps.

### Run the bridge tests first

```bash
xcodebuild test -scheme Rubidium -destination 'platform=iOS Simulator,name=iPhone 15'
```

`BridgeTests.testZsignRespondsToVersionFlag` is the one that matters. If it
fails, the `-Dmain=zsign_main` rename or the OpenSSL link is wrong, and nothing
downstream can work. Fix it before looking at anything else.

### Likely first-build fixes

I could not compile this project while writing it, so budget time for these:

| Symptom | Cause | Fix |
|---|---|---|
| `openssl/x509.h not found` | The xcframework's slice directories differ from the pinned ones | Update `HEADER_SEARCH_PATHS[sdk=...]` in `project.yml` to match `ls Vendor/OpenSSL/OpenSSL.xcframework` |
| Duplicate symbol `_main` | The per-file `-Dmain=zsign_main` flag did not apply | Confirm `zsign.cpp` is listed separately in `project.yml` and excluded from the directory glob |
| `unzip.h not found` | zsign moved its vendored minizip | Update the minizip/zlib header search paths |
| Undefined zlib symbols | System `libz` linked alongside the vendored copy | Do not add `libz.tbd`; the vendored zlib is the only one |
| A `.tar.xz` payload fails to decompress | `COMPRESSION_LZMA` is documented as reading the xz container, but if your SDK's decoder expects a bare LZMA stream instead | Repackage the `.deb` with `gzip -9` compression; `DebExtractorTests` covers the gzip path end to end |
| Alternate icons never appear | The artwork is not checked in | Add `AltIcon-<Name>@2x.png` (120px) and `@3x.png` (180px) to the bundle root for each slot in `Info.plist` › `CFBundleAlternateIcons` |
| zsign rejects the input path | `SigningService` passes the extracted `.app` directory and signs in place, then packages the IPA itself. If your zsign revision only accepts an `.ipa`, this breaks | Change `zsignArguments` to pass the `.ipa` with `-o`, and drop the `ZsignBridge.zip` step in `SigningService` |

---

## Architecture

```
Rubidium/
  App/          Entry point, tab shell, theme, Config.swift
  Bridge/       C interface over zsign (compiled into the ZsignCore target)
  Core/
    Signing/    SigningService, SigningOptions(+Store), IPAMutator, MachOScanner,
                DebExtractor, Decompressor, TweakStore, ElleKitSwapper
    Certificates/  Keychain, identity import (.p12/PEM/key), .mobileprovision parsing
    Sources/    AltStore schema, fetching, image cache, downloads
    Install/    LocalHTTPSServer, ManifestBuilder, TLS identity, diagnostics
    Storage/    Core Data stack, Paths, LibraryStore, InstalledStore
  Features/     SwiftUI, one folder per tab
Vendor/zsign/   git submodule (MIT)
```

### Four things that are not obvious

**zsign has no library API.** It only has `main()`. `zsign.cpp` is compiled with
`-Dmain=zsign_main` and re-entered from `rubidium_zsign_run`, which redirects the
process's stdout/stderr into a pipe to capture the log. That makes signing
process-global and non-reentrant, so it is serialized behind a mutex and a second
concurrent call returns `CRZErrorBusy`.

**`CMSDecoder` is macOS-only.** The obvious way to read a `.mobileprovision` does
not exist on iOS. The embedded plist is unencrypted, so it is located by its
document bounds instead. Rubidium does not verify the CMS signature — the file
came from the user's own Files app, and zsign re-validates the profile against
the certificate at sign time.

**The Core Data model is built in code**, not from an `.xcdatamodeld`. A
hand-authored model file cannot be type-checked and fails at runtime with
unhelpful errors; the code version is verified by the compiler and reviews
readably. Same `NSPersistentContainer`, same migration rules.

**The repository decoder is hand-written**, because live sources disagree with
AltStore's documentation in ways that break synthesized `Codable`:

- `identifier` is frequently absent — the URL is the real identity.
- `screenshots` appears as `[String]`, as `[{imageURL,width,height}]`, and as
  `{iphone:[…], ipad:[…]}`; older sources use `screenshotURLs` instead.
- Many apps carry both flat version fields *and* a `versions` array holding the
  same release. The array wins.
- `appPermissions.privacy` is a dictionary in some sources and an empty array in
  others.
- `size` is usually a number, occasionally a string.

Every collection decodes element-wise, so one malformed app is dropped rather
than discarding the whole repository. `AltSourceDecodingTests` pins each of
these cases.

One rule worth stating explicitly: **the first entry in `versions` is the latest
release**, regardless of date. That is AltStore's documented behaviour and
sorting by date instead is a common bug in third-party clients.

### Signing pipeline

```
extract → scan nested bundles → mutate Info.plist → zsign → package
```

Mutations must happen *before* signing: the signature covers `Info.plist` and
every resource, so editing the bundle afterwards invalidates it.

Options split into two groups. Most are native zsign flags (`-b` bundle ID,
`-l` dylib inject, `-S` file sharing, `-E` strip extensions, and so on) and are
essentially free. The rest — ProMotion, Game Mode, iPad fullscreen, Liquid Glass,
URL-scheme removal, force-localize — are Info.plist edits applied by `IPAMutator`.

`SigningArgumentTests` pins that split: any option in the second group must
produce a command line byte-identical to the default one.

---

## Tweaks

`.deb` packages are unpacked on-device and the dylibs inside are handed to
zsign's `-l`. **No Mach-O structure is parsed or rewritten anywhere in Rubidium** —
that stays inside zsign, which is the whole reason it is vendored.

A `.deb` is an `ar` archive containing `data.tar.{gz,xz}`, so `DebExtractor`
implements both containers. Two notes on the compression:

- **`COMPRESSION_ZLIB` is raw DEFLATE, not gzip.** A `.tar.gz` needs its gzip
  header parsed off by hand first, including the optional FEXTRA/FNAME/FCOMMENT
  fields that shift where the DEFLATE stream begins. Getting this wrong corrupts
  everything after the header, so `DecompressorTests` covers it directly.
- **bzip2 has no system decoder on iOS.** A `.deb` using it is rejected at
  import with an explanation rather than half-unpacked.

Packages are unpacked when imported, not when signing, so a package with no
dylib says so immediately instead of failing a minute into a signing run.

**ElleKit swap** replaces an embedded `CydiaSubstrate` binary with ElleKit's
bytes. It is a file replacement — the install name inside the Mach-O is not
rewritten and does not need to be, since the dependent tweak asks the loader for
a path and the path is what changed. It only replaces a substrate the app
*already* embeds; if a tweak needs one that is not there, inject ElleKit as an
ordinary tweak instead. The UI says this rather than silently doing nothing.

### Entitlements

The default is the profile's entitlements wholesale, which has the highest
success rate. A custom plist **replaces** that set rather than merging into it,
so `EntitlementDiffView` shows what would be lost — dropping an entitlement the
app uses yields an app that installs cleanly and then misbehaves at runtime.

Rubidium does not read the entitlements already embedded in an app binary. Those
live inside the code signature, and extracting them would mean writing exactly
the Mach-O and CMS code this project deliberately does not have.

---

## The install path

Installing on-device means handing a manifest to `itms-services://`, which is
processed by iOS's own installer — not by Rubidium. That imposes constraints
worth understanding before setting it up.

**HTTPS from a publicly trusted certificate is mandatory.** Apps cannot add
roots to the system trust store (`SecTrustSettingsSetTrustSettings` is macOS
only) and the installer ignores user-installed configuration profiles, so a
self-signed certificate cannot be made to work. The arrangement that does work:

1. Point a domain you control at loopback — an A record for, say,
   `install.example.com` with the value `127.0.0.1`.
2. Get a real certificate for it from any public CA. A DNS-01 challenge issues
   one for a domain that does not resolve to a reachable server.
3. Bundle it as PKCS#12:
   `openssl pkcs12 -export -out server.p12 -inkey privkey.pem -in fullchain.pem`
4. Import it in Settings › Installation and run diagnostics.

Rubidium's listener binds to `127.0.0.1`, so no traffic leaves the device — DNS
is only used to steer the installer back to loopback.

**Two limits are structural, not bugs:**

- *The handoff is one-way.* There is no completion callback and no error
  channel. Rubidium knows it handed the URL to iOS; it cannot know whether the
  install succeeded. The Installed tab is a log of handoffs, not a verified
  inventory, and it says so.
- *The server must outlive the handoff.* Opening the URL backgrounds Rubidium,
  and a backgrounded app stops being scheduled — which would kill the server the
  installer is downloading from. A background task assertion buys roughly 30
  seconds. That is enough for a loopback transfer of most IPAs, but it is a
  ceiling rather than a margin; the install sheet counts it down and offers to
  extend it.

**Diagnostics exist because every failure here looks identical.** DNS pointing
at the wrong address, an expired certificate, a missing intermediate, DNS
rebinding protection on your router — iOS reports all of them as "Unable to
Install". The diagnostics screen tests each link separately and finishes with a
real TLS handshake against Rubidium's own listener using the system trust store,
which is exactly what the installer does. Passing it means the certificate,
chain, hostname match and expiry are all genuinely acceptable.

Certificates from public CAs expire every 90 days or so. When yours does,
installs stop and diagnostics will name the reason.

---

## Licensing

Rubidium is MIT-compatible and shares no code with Feather, which is GPL-3.0.
Feather was an architectural reference only.

| Component | License |
|---|---|
| [zsign](https://github.com/zhlynn/zsign) | MIT |
| [OpenSSL](https://www.openssl.org) | Apache-2.0 |

---

## Non-goals

No custom Mach-O or CMS signing implementation — zsign only. No Apple Developer
Portal API integration; you supply your own certificate and `.mobileprovision`. No
App Store distribution path, no telemetry, no cert auto-renewal.
