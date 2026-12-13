# Rubidium

On-device iOS app signer and installer. Import your own Apple Developer certificate,
re-sign `.ipa` files, and install them without a Mac.

Rubidium is sideloaded, not App Store distributed. It cannot install itself for the
first time, so the first install goes through a sideloader you already have. See
[Installing](#installing).

---

## Status

The latest version is on [GitHub Releases](https://github.com/phanxne/Rubidium/releases/latest).
See the [roadmap](docs/ROADMAP.md), the [full feature list](docs/FEATURES.md) and
the [changelog](CHANGELOG.md). What works today:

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

## Installing

Rubidium runs on iOS 15 and later.

1. Download `Rubidium-<version>.ipa` from the
   [latest release](https://github.com/phanxne/Rubidium/releases/latest). It is
   unsigned, so it has to be signed before iOS will install it.
2. Sign and install it with a sideloader you already use:
   - **AltStore or SideStore:** in My Apps, tap **+** and choose the IPA.
   - **Sideloadly** on a Mac or PC: connect the phone, drop in the IPA and sign
     it with your Apple ID.
   - Any other signer that takes your own certificate and provisioning profile.
3. Open Rubidium. Get Started leads you through adding a repository, importing
   your certificate and setting up installing.

Apps signed with a free Apple ID stop opening after seven days until they are
signed again, and that includes Rubidium itself.

Each release lists the IPA's SHA-256. To check a download:

```bash
shasum -a 256 Rubidium-0.1.0.ipa
```

To build it yourself instead, see [Building](#building).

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
xcodebuild test -scheme Rubidium -destination 'platform=iOS Simulator,name=iPhone 17'
```

`BridgeTests.testZsignRespondsToVersionFlag` is the one that matters. If it
fails, the `-Dmain=zsign_main` rename or the OpenSSL link is wrong, and nothing
downstream can work. Fix it before looking at anything else.

### Releasing

```bash
make ipa                # unsigned IPA in build/release, to check a build locally
```

Releases are built on GitHub, not on a developer's Mac, by
[`.github/workflows/release.yml`](.github/workflows/release.yml):

1. Set `MARKETING_VERSION` in `project.yml` and raise `CURRENT_PROJECT_VERSION`.
2. In `CHANGELOG.md`, turn Unreleased into a section for the version and date,
   and add an empty Unreleased above it.
3. Merge to `main`, then tag and push: `git tag v0.1.0 && git push origin v0.1.0`.

The workflow builds the tag, checks the tag matches the app's version, and
creates the release with the IPA, its SHA-256 and that version's changelog
section. Running the workflow by hand builds the IPA without releasing it.

### Likely first-build fixes

If the first build fails, look here:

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

iOS only accepts the manifest over HTTPS from a certificate the device trusts.
There are two ways to provide that, chosen in Settings › Installation.

**Fully Local** serves everything from the phone. Rubidium makes its own
certificate authority on the device, and you trust it once:

1. In Settings › Installation, tap Save trust profile and save it to Files.
2. Open the file, then install it from Settings › Profile Downloaded.
3. In Settings › General › About › Certificate Trust Settings, switch on
   Rubidium Local Install.
4. Run diagnostics in Rubidium. Allow Local Network access when iOS asks.

Installs are served from the phone's own `.local` name, so Wi-Fi is needed. The
installer refuses a bare IP address.

**Semi Local** serves only the app from the phone, and an HTTPS endpoint you run
builds the manifest. There is nothing to trust on the phone, but the endpoint
sees the app's identifier, name and version and the phone's local address. None
is set by default. [Tools/manifest-endpoint](Tools/manifest-endpoint/README.md)
is one you can deploy.

**Two limits are structural, not bugs:**

- *The handoff is one-way.* There is no completion callback and no error
  channel. Rubidium can see what iOS fetched from its server, but not whether the
  install succeeded. The Installed tab checks for each app afterwards as well as
  iOS allows.
- *The server must outlive the handoff.* Opening the URL backgrounds Rubidium,
  and iOS suspends background apps, which would stop the server mid-download.
  Rubidium plays silent audio during an install to stay running, and stops when
  the install ends.

**Diagnostics exist because every failure here looks identical.** An untrusted
certificate, a name that does not resolve, a server that cannot be reached: iOS
reports all of them as "Unable to Install". The diagnostics screen tests each
link separately and finishes with a real TLS handshake against Rubidium's own
server.

---

## Licensing

Rubidium is licensed under the [GNU General Public License v3.0](LICENSE). If you
distribute a changed version, you have to share its source under the same licence.

It shares no code with Feather, which was an architectural reference only. It
builds on:

| Component | License |
|---|---|
| [zsign](https://github.com/zhlynn/zsign) | MIT |
| [OpenSSL](https://www.openssl.org) | Apache-2.0 |

---

## Non-goals

No custom Mach-O or CMS signing implementation — zsign only. No Apple Developer
Portal API integration; you supply your own certificate and `.mobileprovision`. No
App Store distribution path, no telemetry, no cert auto-renewal.
