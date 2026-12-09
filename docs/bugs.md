# Bug record

Past reviews and the bugs they fixed. Open bugs are in [GitHub Issues](https://github.com/phanxne/Rubidium/issues); do not add new ones here. Some commit hashes below are from before the history was rewritten and no longer resolve.

## Pass of 2026-11-12

**Scope:** every authored Swift and C++ source file under `Rubidium/` (7 areas, 147 reader and skeptic passes). Each candidate was handed to two independent verifiers told to refute it; 70 candidates, 63 survived, 7 were refuted. All 63 were fixed the same day (commit `0cb1e41`) and the 270-test suite passes.

| Severity | Found | Fixed |
|---|---|---|
| 🔴 Critical | 3 | 3 |
| 🟡 Intermediate | 28 | 28 |
| 🟢 Normal | 32 | 32 |

Findings that were fixed in part and what is left:

- **Installed-app marker slots for random-bundle-ID signs** are still allocated at sign time rather than install-record time. Eviction now prefers unconfirmed owners, so the pool cannot wedge, but a slot can be held until it is recycled.
- **DebExtractor** still runs synchronously on the main actor through `TweakStore`; the parsing is now bounded and safe but not off-thread.
- **Local CA** has no `nameConstraints` extension; the trust-profile text now says what it signs for.
- **Semi Local /install page** is per-install and limited to three requests, but has no peer check.
- **TLS leaf identities** are cached per host (six hours) so the keychain stops growing per install; imported items are not deleted because that would invalidate the identity in use.

| # | Severity | Where | Finding |
|---|---|---|---|
| 0 | critical | `Rubidium/Features/Discover/PagedRail.swift:198` | Pre-iOS 17 rail renders rows in a detached UIHostingController, so EnvironmentObjects are missing and the app crashes |
| 1 | critical | `Rubidium/Bridge/RubidiumZsign.cpp:459` | Zip extraction follows planted symlinks, so an untrusted IPA can write outside the destination (zip-slip via symlink) |
| 2 | critical | `Rubidium/Core/Sources/AltSourceDecoding.swift:90` | Huge JSON number in `size` crashes the app (Int64(Double) trap) |
| 3 | intermediate | `Rubidium/Features/Discover/PagedRail.swift:99` | Rails keep stale BrowseApp copies after a refresh, so Get downloads an old build |
| 4 | intermediate | `Rubidium/Features/Discover/DiscoverTab.swift:353` | Search recomputes the whole-catalogue aggregate on the main thread on every body pass |
| 5 | intermediate | `Rubidium/Core/Install/InstallQueue.swift:388` | Queue marks an entry Installed even when the grace-end report later fails the job |
| 6 | intermediate | `Rubidium/Core/Install/InstallCoordinator.swift:231` | reconcileServing's expiry path tears down without reportDelivery, leaving the record and countdown unresolved |
| 7 | intermediate | `Rubidium/Core/Install/InstallCoordinator.swift:318` | Server claim is checked before signing, not before the server is started |
| 8 | intermediate | `Rubidium/Core/Install/LocalHTTPSServer.swift:608` | A Range request that reaches EOF marks the whole payload as delivered |
| 9 | intermediate | `Rubidium/Core/Install/InstallCoordinator.swift:928` | A failed install withdraws the row of an app that was already installed |
| 10 | intermediate | `Rubidium/Core/Install/BackgroundStager.swift:217` | Background stager re-signs apps it already staged on every run |
| 11 | intermediate | `Rubidium/Core/Install/TLSIdentityStore.swift:231` | Any Keychain read error regenerates and overwrites the trusted root CA |
| 12 | intermediate | `Rubidium/Core/Signing/DebExtractor.swift:196` | Malformed tar header with a negative size field traps or hangs the app (crafted .deb) |
| 13 | intermediate | `Rubidium/Core/Signing/DebExtractor.swift:224` | A symlinked .dylib in a .deb is imported as a dangling absolute link, so the tweak can never be injected |
| 14 | intermediate | `Rubidium/Core/Signing/TweakStore.swift:165` | Replacing a catalog tweak with a newer build orphans its ID in every saved signing option, and the sign silently drops the tweak |
| 15 | intermediate | `Rubidium/Core/Signing/SigningService.swift:141` | SigningService never observes task cancellation and no caller passes isCancelled, so cancelling a queue does not stop the sign |
| 16 | intermediate | `Rubidium/Core/Sources/SourceStore.swift:542` | Deterministic row id collides for same-named listings in one repo |
| 17 | intermediate | `Rubidium/Core/Sources/SourceStore.swift:430` | Refresh applies fetched data to a source row deleted during the await |
| 18 | intermediate | `Rubidium/Core/Sources/AppDownloader.swift:203` | Re-tapping Get on a listing whose transfer failed leaves a resumable orphan record that auto-resumes next launch and imports a duplicate |
| 19 | intermediate | `Rubidium/Core/Sources/AppDownloader.swift:221` | download() on a listing that is already downloading starts a second URLSession task for the same record |
| 20 | intermediate | `Rubidium/Core/Sources/RemoteImage.swift:129` | RemoteImage never loads the new image when url changes during an in-flight load |
| 21 | intermediate | `Rubidium/Core/Storage/DetectionMarker.swift:41` | Marker slot eviction leaves the evicted app's 'seen' flag, so a still-installed app is dropped from Installed |
| 22 | intermediate | `Rubidium/Core/Tweaks/TweakFetcher.swift:173` | Remote catalog `id` is used unsanitised as a cache filename (path traversal write) |
| 23 | intermediate | `Rubidium/Core/Tweaks/TweakCatalogStore.swift:121` | Validators are adopted/persisted without the catalog, so a 304 can leave the catalog empty forever |
| 24 | intermediate | `Rubidium/Core/Signing/TweakStore.swift:165` | Catalog tweak slug is global in TweakStore but only unique per entry in the catalog |
| 25 | intermediate | `Rubidium/Core/Install/InstallQueue.swift:389` | Queue marks an install Done after the coordinator has already reported it failed |
| 26 | intermediate | `Rubidium/Core/Sources/SourceStore.swift:435` | Deleting a source while it is refreshing writes to a deleted Core Data row |
| 27 | intermediate | `Rubidium/Features/Sources/AppDetailView.swift:158` | Picking a build from another listing sets selectedVersion that is then used with this listing's app |
| 28 | intermediate | `Rubidium/Features/Library/LibraryTab.swift:263` | No re-entrancy guard on Library Install, so a double tap runs two concurrent installs against one server |
| 29 | intermediate | `Rubidium/Features/Installed/CertificateRolloverView.swift:192` | Re-sign Apps ignores the certificate picked in its own 'Sign with' picker |
| 30 | intermediate | `Rubidium/Features/Signing/PrepareSignSheet.swift:310` | Start Signing can be tapped repeatedly; each tap signs and installs again |
| 31 | normal | `Rubidium/Features/Components/DocumentPicker.swift:56` | Picked document copies are never deleted, doubling disk use for imported IPAs |
| 32 | normal | `Rubidium/App/Theme/Theme.swift:198` | Custom accent colour is never restored: selectCustom() persists accentPresetID as removed |
| 33 | normal | `Rubidium/Core/Install/InstallQueue.swift:327` | A cancelled queue's in-flight work overwrites the Cancelled state |
| 34 | normal | `Rubidium/Core/Install/InstallDiagnostics.swift:116` | Diagnostics report a false DNS failure for the device's .local name |
| 35 | normal | `Rubidium/Core/Install/ManifestBuilder.swift:97` | Semi Local install values are concatenated into the query without encoding |
| 36 | normal | `Rubidium/Core/Install/LocalHTTPSServer.swift:469` | Semi Local /install page is served at a fixed path on all interfaces and reveals the unguessable IPA URL |
| 37 | normal | `Rubidium/Core/Install/TLSIdentityStore.swift:177` | verifyTrust reports server start or identity errors as 'untrusted' |
| 38 | normal | `Rubidium/Core/Install/TLSIdentityStore.swift:350` | Each SecPKCS12Import adds another key and identity to the Keychain, and none are removed |
| 39 | normal | `Rubidium/Core/Install/InstallCoordinator.swift:361` | Signed IPA is orphaned when the Library insert fails in signAndInstall |
| 40 | normal | `Rubidium/Core/Install/InstallDiagnostics.swift:92` | Stale user-facing text from the removed certificate import, and an untrue claim about the root |
| 41 | normal | `Rubidium/Core/Install/InstallKeepAlive.swift:50` | InstallKeepAlive attaches a new source node on every start and leaves the audio session active when the engine fails to start |
| 42 | normal | `Rubidium/Core/Signing/SigningService.swift:332` | A failed or cancelled package step leaves a partial IPA in Signed/ |
| 43 | normal | `Rubidium/Core/Signing/IPAMutator.swift:247` | Every sign, including dry runs, failed signs and randomised-ID signs, permanently consumes a detection-marker slot |
| 44 | normal | `Rubidium/Core/Sources/AppCategoryLookup.swift:483` | currentVersionReleaseDate is always nil: ISO8601 formatter requires fractional seconds |
| 45 | normal | `Rubidium/Core/Sources/AppCategoryLookup.swift:549` | Batched App Store lookup discards all earlier chunks if one chunk fails |
| 46 | normal | `Rubidium/Core/Sources/SourceStore.swift:416` | lastError is cleared at the start of every refresh, so refreshAll hides all but the last source's failure |
| 47 | normal | `Rubidium/Core/Sources/RemoteImage.swift:79` | Memory cache cost uses compressed data size, so the 64 MB limit does not bound memory |
| 48 | normal | `Rubidium/Core/Tweaks/TweakFetcher.swift:141` | Force-unwrapped URL built from remote `repo` crashes on a malformed catalog value |
| 49 | normal | `Rubidium/Core/Certificates/ExpiryNotifier.swift:110` | ExpiryNotifier.reschedule is re-entrant and overstates scheduledCount |
| 50 | normal | `Rubidium/Core/Storage/CoreDataStack.swift:90` | saveViewContext swallows failures; callers leave orphaned files/secrets or delete files for rows that still exist |
| 51 | normal | `Rubidium/Core/Certificates/CertificateImporter.swift:146` | Any non-auth SecPKCS12Import failure falls through to the bare-key branch |
| 52 | normal | `Rubidium/Core/Install/InstallQueue.swift:327` | Cancelling the queue is overwritten when an in-flight sign finishes |
| 53 | normal | `Rubidium/Core/Install/InstallQueue.swift:287` | Free-space check runs before the reusable-signature shortcut |
| 54 | normal | `Rubidium/Core/Install/InstallQueue.swift:307` | Reusable-signature lookup ignores the bundle identifier that resign/update entries require |
| 55 | normal | `Rubidium/Features/Sources/RepositoriesSheet.swift:114` | Source reordering is unreachable: .onMove with no edit mode |
| 56 | normal | `Rubidium/Features/Sources/AddSourceSheet.swift:79` | Clipboard is read inside the view body on every re-render |
| 57 | normal | `Rubidium/Features/Sources/PrivacyPermission.swift:169` | WrappingChips height is estimated from the screen width, not the width it is laid out in |
| 58 | normal | `Rubidium/Features/Signing/PrepareSignSheet.swift:206` | Picking a certificate silently reverts a custom bundle identifier |
| 59 | normal | `Rubidium/Features/Certificates/ImportCertificateSheet.swift:169` | Import stays enabled after a mismatch warning, so a second tap imports a duplicate certificate |
| 60 | normal | `Rubidium/Features/Settings/SigningOptionsView.swift:43` | 'Save preset' alert relies on a TextField inside an alert, which is iOS 16+ only |
| 61 | normal | `Rubidium/Features/Signing/PrepareSignSheet.swift:84` | Replacement icon path is a transient picker copy but is persisted in saved options |
| 62 | normal | `Rubidium/Features/Settings/EntitlementsView.swift:99` | Replacing or clearing a custom entitlements file leaks the previous copy |

---

## Earlier pass — 2026-09-12

**Scope of this pass:** the 19 commits between `3e18c9a` ("Rebrand Crucible to Rubidium", the commit the previous pass audited) and `04e6d7a` — 113 files, ~7,300 insertions. Swift sources under `Rubidium/` were read; `.icon` bundles, `project.yml`, `Info.plist` and `RubidiumTests/` were not audited for their own defects. Everything before `3e18c9a` was covered by the 2026-09-02 pass below and was not re-read, except to re-verify that pass's five open findings.

**Re-verification of the previous pass:** BUG-025 is now resolved — `IDTTSScanner.swift` and every reference to it are gone. BUG-026 through BUG-029 were open at the time of this pass and were resolved later the same day, when the modules they hung on were deleted.

## Summary
- Critical: 0 open, 8 fixed
- Intermediate: 0 open, 23 fixed (+1 closed as not a defect)
- Normal: 0 open, 34 fixed

**Nothing is open.**

All fifteen findings of this pass were fixed on 2026-09-12, and so were the four carried
over from the 2026-09-02 pass: the user chose to delete both dead modules, which resolved
BUG-026 and BUG-027 and took BUG-028 and BUG-029 with them. BUG-063 was found while
verifying those deletions.

**BUG-064 through BUG-066 came from a session on real hardware** — an iPhone 11 driven
through iPhone Mirroring, with a real certificate — rather than from reading code. All
three are on the install path, which the simulator cannot exercise at all: there is no
OTA install machinery behind `itms-services://` there. BUG-064 and BUG-066 are fixed. BUG-065 was
closed as not a defect: the missing install prompt was iPhone Mirroring suppressing it,
confirmed by running the same install on the phone directly.

Two themes run through the new findings. The first is **identity**: the same mistake the previous pass found three times — treating one name or identifier as if it picked out one thing — reappears in the update checker (BUG-048), the featured-apps lookup (BUG-051) and the mod labeller (BUG-061). The second is **state that outlives what produced it**: a `defer` that fires on the failure path it was not written for (BUG-049), a rail whose cached layout survives the data it was built from (BUG-050), a cancelled queue's task clearing a later run's flags (BUG-053), and a per-app accent that persists onto the next app (BUG-055).

BUG-048 is the most consequential: as written, the update checker cannot offer an update for any build whose repository listing name differs from the name inside the IPA, which is nearly every modded build in the repositories this app is built around.

---

## 🔴 Critical

None open. BUG-048 and BUG-049 were fixed on 2026-09-12; both are under **Resolved**.

## 🟡 Intermediate

None open. BUG-050 through BUG-053 and BUG-066 were fixed on 2026-09-12; BUG-065 was
closed the same day as not a defect.

## 🟢 Normal

None open. BUG-054 through BUG-063 were fixed on 2026-09-12, as were BUG-026
through BUG-029 from the previous pass.

---


## Previous pass — 2026-09-02 (fixes applied 2026-09-03)

**Scope:** `Rubidium/` — the 109 authored Swift files (23,787 lines). `Vendor/` (zsign, OpenSSL, minizip), `build/`, `graphify-out/` and `.git` were excluded as third-party or generated. `RubidiumTests/` was read only as evidence of what production code is reachable.

**Not covered by that pass:** the Radioactive joke-feature views, `EntitlementsView.swift`, `SettingsTab.swift` and `LibraryTab.swift` were not read line by line. Everything on the browse → download → sign → install → update path was.

42 of that pass's 47 findings were fixed and verified: full rebuild, all 197 `RubidiumTests` passing, and a clean simulator launch on the existing on-disk store. Three of its five Critical findings were the same underlying mistake — treating a bundle identifier as if it identified an app — repeated in three places.

### The four that outlived that pass

BUG-026 through BUG-029 stayed open because each turned on a product decision
rather than on a defect: whether a module nothing calls should be finished or
deleted. That decision was taken on 2026-09-12 — delete both — and all four are
under **✅ Resolved**.

---

## ✅ Resolved

### BUG-001: "Give it more time" immediately kills the install server — Fixed 2026-09-03
- **File:** `Rubidium/Core/Install/InstallCoordinator.swift:462`
- **Issue:** `startGracePeriod(job:)` cancelled the previous grace task and started a new one. The cancelled task resumed from `try? await Task.sleep`, exited its loop, and then ran its tail unconditionally, tearing down the server and background assertion the new task had just established.
- **Fix:** Added `guard !Task.isCancelled else { return }` before the tail, so only a countdown that actually ran to completion may stop the server.

### BUG-002: The iTunes rate limiter did not limit; it batched into one burst — Fixed 2026-09-03
- **File:** `Rubidium/Core/Sources/AppCategoryLookup.swift:275`
- **Issue:** `waitForSlot()` read `lastRequestAt`, computed a delay, and `await`ed `Task.sleep` — a suspension point, so every queued task read the same `lastRequestAt` before any of them wrote it back, and all woke at the same instant.
- **Fix:** Replaced the read-then-sleep pattern with a reservation (`nextSlot`) claimed synchronously before suspending, so each caller books a distinct slot.

### BUG-003: "Sign" on one mod's page signed a different mod's IPA — Fixed (pre-existing on disk, verified 2026-09-03)
- **File:** `Rubidium/Features/Sources/AppDetailView.swift`
- **Issue:** `existingDownload` matched library items on `bundleIdentifier` alone.
- **Fix:** `LibraryItem` now carries `sourceAppName` (the repository's own listing name), and `existingDownload` matches via `LibraryStore.unsignedOriginals(forListing:sourceName:bundleIdentifier:)`, which requires bundle identifier, listing name and repository to all agree. A row with no recorded listing name matches nothing. During this pass, the underlying Core Data attribute backing this field was found to have been renamed from `sourceAppBundleID` to `sourceAppName` — since the model is built in code, that rename changes the entity's version hash and would fail `loadPersistentStores` for anyone with an existing store, falling through to `destroyStore()`. Reverted the on-disk attribute name and exposed it to Swift via a computed alias (`ManagedObjects.swift`) so the fix costs nothing for existing installs.

### BUG-004: The GET button disappeared for a mod that was never downloaded — Fixed (pre-existing on disk, verified 2026-09-03)
- **File:** `Rubidium/Features/Sources/SourcesTab.swift`
- **Issue:** `AppRow.isDownloaded` used the same defective bundle-identifier-only test as BUG-003.
- **Fix:** Now uses `unsignedOriginals(forListing:sourceName:bundleIdentifier:)`, same as BUG-003.

### BUG-005: A duplicate id in the hosted tweak catalog crashed the app — Fixed 2026-09-03
- **File:** `Rubidium/Core/Tweaks/TweakCatalog.swift:107`
- **Issue:** `Dictionary(uniqueKeysWithValues:)` trapped on a duplicate key in remote, unvalidated JSON.
- **Fix:** Switched to `Dictionary(_:uniquingKeysWith:)`, keeping the first entry for a duplicate id rather than crashing.

### BUG-006: `onReceive` on a `@Published` array read the pre-change value — Fixed 2026-09-03
- **File:** `Rubidium/Features/Installed/InstalledTab.swift:71`
- **Issue:** `Published.Publisher` emits on `willSet`, so `refreshUpdates()` inside `.onReceive(installed.$apps)`/`.onReceive(sources.$apps)` read the store's *previous* array.
- **Fix:** Hopped with `Task { @MainActor in refreshUpdates() }`, matching the pattern already documented and used in `RootTabView.swift` and (after this pass) `DiscoverTab.swift`.

### BUG-007: Same stale-publisher read rebuilt the Discover feed from the old catalog — Fixed (pre-existing on disk, verified 2026-09-03)
- **File:** `Rubidium/Features/Discover/DiscoverTab.swift`
- **Fix:** `.onReceive(sources.$apps)` now hops via `Task { @MainActor in rebuildCatalog() }`.

### BUG-008: "Update All" stopped after the first app even when it succeeded — Fixed 2026-09-03
- **File:** `Rubidium/Features/Installed/InstalledTab.swift:236`
- **Issue:** `signSheetDismissed()` inferred success by comparing the recorded install version against the repository's declared version string — which routinely disagrees with the signed IPA's own `CFBundleShortVersionString`.
- **Fix:** Now compares `InstalledStore`'s freshly-stamped `installedAt` timestamp against the moment the sign sheet opened (`updateAttemptStartedAt`), which is true exactly when the install actually landed, regardless of version-string disagreement.

### BUG-009: A per-app "Display name" set in the options editor was discarded at sign time — Fixed 2026-09-03
- **File:** `Rubidium/Features/Signing/PrepareSignSheet.swift:279`
- **Issue:** `prefill()` reset the sheet's `displayName` state to `""` after loading options that could carry a saved value, and `resolvedOptions` always overwrote the loaded value with the (now-empty) state.
- **Fix:** `displayName` is now seeded from `options.displayName ?? ""` after the per-app options load, the same way `bundleIdentifier` is seeded.

### BUG-010: `bundleVersion` rewrote the version after it had already been read — Fixed 2026-09-03
- **File:** `Rubidium/Core/Signing/SigningService.swift:242`
- **Issue:** `SigningResult.version` was read from the Info.plist before zsign ran; when `options.bundleVersion` was set, zsign's `-r` flag rewrote the signed output's version, but the result kept the stale pre-rewrite value.
- **Fix:** Added `resolvedVersion`, preferring a non-empty `options.bundleVersion` over the inspected value, and used it for both the dry-run and real `SigningResult`.

### BUG-011: The variant picker opened with its Get button disabled — Fixed 2026-09-03
- **File:** `Rubidium/Features/Sources/AppDetailView.swift:909`
- **Issue:** `beginGet()` never seeded `selectedVersion`, which starts nil, so the sheet opened with "-" and a disabled Get pill.
- **Fix:** `beginGet()` now seeds `selectedVersion` from the on-screen build before presenting the sheet.

### BUG-012: Switching to another build could fall back to an incompatible version — Fixed 2026-09-03
- **File:** `Rubidium/Features/Installed/InstalledTab.swift:576`
- **Issue:** `beginSwitch(to:)` fell back to `latestVersion` when nothing compatible existed, silently downloading and installing a build the device cannot run.
- **Fix:** Now returns early with a clear `switchError` when no compatible version exists, rather than falling back.

### BUG-013: Two installs shared one server, and starting the second killed the first — Fixed 2026-09-03
- **File:** `Rubidium/Core/Install/LocalHTTPSServer.swift:92`
- **Issue:** `InstallCoordinator` owned a single server; a second `signAndInstall`/`install` call cut off the first job's in-flight transfer, including during its 25-second grace window (a state `activeJob`'s terminal-stage check did not cover).
- **Fix:** Added a guard on `server.isRunning` — true from the start of serving through the end of the grace period — at the top of both `signAndInstall` and `install`, refusing a second install with a clear message while one is in progress.

### BUG-014: An already-expired certificate reported as "Expires today" for 24 hours — Fixed 2026-09-03
- **File:** `Rubidium/Core/Certificates/CertificateStore.swift:60`
- **Issue:** `daysRemaining`'s `Calendar.dateComponents([.day], ...)` truncates toward zero, so an expiry between one second and 24 hours in the past yielded `0`, not `-1`, and `days < 0` never caught it.
- **Fix:** `status` now checks `expirationDate > Date()` directly before any day-count arithmetic.

### BUG-015: A corrupt Core Data store was destroyed and never rebuilt — Fixed 2026-09-03
- **File:** `Rubidium/Core/Storage/CoreDataStack.swift:54`
- **Issue:** The `loadPersistentStores` failure handler called `destroyStore()` but never reloaded, so the whole session ran with no persistent store at all.
- **Fix:** Added a second `container.loadPersistentStores` call after `destroyStore()`.

### BUG-016: The Discover feed rescanned the whole catalogue twice per body pass — Fixed (pre-existing on disk, verified 2026-09-03)
- **File:** `Rubidium/Features/Discover/DiscoverTab.swift`
- **Fix:** `hero` and `chartToppers` moved into the cached `Feed` struct (`rebuildDerived()`), and `AppCategoryStore.resolved` publishing was batched behind a `revision` counter (see BUG-018/BUG-019's fix) so a browse session's 200 resolutions redraw once per coalescing window instead of 200 times.

### BUG-017: All Repositories re-derived the entire aggregated list on every body pass — Fixed (pre-existing on disk, verified 2026-09-03)
- **File:** `Rubidium/Features/Sources/SourcesTab.swift`
- **Fix:** `AllRepositoriesView` now caches `results`/`sections` in `@State`, recomputed on explicit signals (`onAppear`, search/filter changes, `sources.$apps`, `categories.$revision`) rather than inline in the body.

### BUG-018: The metadata cache was rewritten in full after every single lookup — Fixed (pre-existing on disk, verified 2026-09-03)
- **File:** `Rubidium/Core/Sources/AppCategoryStore.swift:182`
- **Fix:** `noteChanged()` marks the cache dirty and flushes on a 2-second coalescing window shared with the `revision` batching, instead of writing on every resolution.

### BUG-019: One transient network failure blocked an app's metadata for the whole session — Fixed 2026-09-03
- **File:** `Rubidium/Core/Sources/AppCategoryStore.swift:188`
- **Issue:** `resolveOne`'s catch recorded a permanent miss for every error kind, including 403s and timeouts guaranteed by BUG-002's burst.
- **Fix:** Split the catch: only `AppCategoryLookup.LookupError.notFound` records a permanent miss. Other errors (rate limits, transport failures) are left retryable.

### BUG-020: Every `BrowseApp` changed identity on every repository refresh — Fixed 2026-09-03
- **File:** `Rubidium/Core/Sources/SourceStore.swift:351`
- **Issue:** `apply(_:to:in:)` deleted and recreated every `CDStoreApp` row with `appRow.id = UUID()` on each refresh, so `BrowseApp.id` never survived a refresh even for an unchanged listing.
- **Fix:** Added `deterministicID(sourceID:bundleIdentifier:name:)`, a SHA-256-derived, name-based (v5) UUID keyed on `(repository, bundle identifier, listing name)`. An unchanged listing now keeps the same id across refreshes; a genuinely new or renamed one still gets a fresh one.

### BUG-021: The server-start continuation could hang forever — Fixed 2026-09-03
- **File:** `Rubidium/Core/Install/LocalHTTPSServer.swift:128`
- **Issue:** The listener's `.waiting` state had no handling and no timeout, so `await server.start(...)` could hang indefinitely with no error and no way to cancel.
- **Fix:** Added a `queue.asyncAfter` backstop (`startTimeout`, 10s) that resumes with a new `LocalServerError.startTimedOut` and cancels the listener if `.ready`/`.failed`/`.cancelled` never arrives in time.

### BUG-022: Download jobs were keyed by bundle identifier, so two mods clobbered each other — Fixed 2026-09-03
- **File:** `Rubidium/Core/Sources/AppDownloader.swift:178`
- **Issue:** `job(forBundleIdentifier:)` and the dedupe in `download(...)` matched on bundle identifier alone, so two mods sharing one bundle ID overwrote each other's progress state.
- **Fix:** `Job` gained `sourceName`; lookup and dedupe now match on the full `(repository, listing name, bundle identifier)` triple via `job(forListing:sourceName:bundleIdentifier:)`. Updated all three call sites (`AppDetailView`, `SourcesTab.AppRow`, `InstalledTab.updateState`).

### BUG-023: Discover's category buckets never updated as real metadata arrived — Fixed (pre-existing on disk, verified 2026-09-03)
- **File:** `Rubidium/Features/Discover/DiscoverTab.swift:304`
- **Fix:** `rebuildDerived()` re-buckets categories on every `categories.$revision` tick, not just on `onAppear`/refresh, so tiles move off the keyword guess as real App Store metadata resolves.

### BUG-024: `isPatreonGated` tested for key presence, not for a truthy value — Fixed 2026-09-03
- **File:** `Rubidium/Core/Sources/AltSourceDecoding.swift:331`
- **Issue:** `container.contains("patreon")` marked an app gated for `null`, `false` or `{}`.
- **Fix:** Uses `container.bool("patreon") ?? false`, decoding the actual value.

### BUG-030: Finished jobs were never cleared from either queue — Fixed 2026-09-03
- **Files:** `Rubidium/Core/Install/InstallCoordinator.swift:122`, `Rubidium/Core/Sources/AppDownloader.swift:238`
- **Issue:** `clearFinished()` on both types, and `InstallCoordinator.dismiss(_:)`, had no callers, so both job arrays grew for the process lifetime.
- **Fix:** `InstallSheet`'s Done/Hide button now calls `installer.dismiss(job)` when the job is terminal. `AppDownloader.download(...)` now calls `clearFinished()` at the start of every new download, sweeping accumulated terminal jobs opportunistically.

### BUG-031: `stripLocalizations` only scanned the top level of the bundle — Fixed 2026-09-03
- **File:** `Rubidium/Core/Signing/IPAMutator.swift:354`
- **Issue:** Used `contentsOfDirectory`, not a recursive enumerator, so `.lproj` directories inside `Frameworks/`, `PlugIns/` and nested bundles survived.
- **Fix:** Switched to `FileManager.enumerator`, skipping descendants of a removed `.lproj` directory.

### BUG-032: Half-star ratings rendered as full stars — Fixed 2026-09-03
- **File:** `Rubidium/Features/Sources/AppDetailView.swift:424`
- **Issue:** `starSymbol` rounded to the nearest whole star, so 4.5 drew identically to 5.0.
- **Fix:** Rounds to the nearest half star and draws `star.leadinghalf.filled` for the half-filled position.

### BUG-033: `formattedCount` rendered 999,999 as "1000K" — Fixed 2026-09-03
- **File:** `Rubidium/Features/Sources/AppDetailView.swift:429`
- **Issue:** `"%.0fK"` rounded 999.999 up to 1000 without crossing into the million branch.
- **Fix:** Rounds the thousands value first and routes to the million branch when that rounds up to 1000.

### BUG-034: Source sort indices collided after a delete — Fixed 2026-09-03
- **File:** `Rubidium/Core/Sources/SourceStore.swift:244`
- **Issue:** `add` assigned `sources.count` as the new index; `delete` never renumbered survivors, so a later add could collide with an existing index.
- **Fix:** `delete(_:)` now renumbers all remaining rows sequentially by their current sort order after the delete.

### BUG-035: A stale refresh error stayed on screen after a successful refresh — Fixed 2026-09-03
- **Files:** `Rubidium/Core/Tweaks/TweakCatalogStore.swift:95`, `Rubidium/Core/Sources/SourceStore.swift:282`
- **Issue:** `lastError` was set on failure but never cleared on success in either store.
- **Fix:** Both `refresh()` methods now clear `lastError` at the start of each attempt.

### BUG-036: A 304 response did not persist the fetch timestamp — Fixed 2026-09-03
- **File:** `Rubidium/Core/Tweaks/TweakCatalogStore.swift:86`
- **Issue:** `lastFetch` was updated in memory but `persist(...)` (which writes it to disk) was skipped on the `isModified == false` path.
- **Fix:** Split `persist(_:)` into `persistValidators()` (etag/lastModified/lastFetch only) and the catalog write; the 304 path now calls `persistValidators()`.

### BUG-037: "Install Modified" could end with no result and no error — Fixed 2026-09-03
- **File:** `Rubidium/Features/Sources/AppDetailView.swift:680`
- **Issue:** The guard on a missing library item returned silently without setting `modInstallError`.
- **Fix:** Now throws `ModInstallError.downloadFailed` with an explanatory message on that path, matching `InstalledTab.beginUpdate`'s handling.

### BUG-038: A failed library lookup stranded the Update All queue — Fixed 2026-09-03
- **File:** `Rubidium/Features/Installed/InstalledTab.swift:277`
- **Issue:** The "download finished but file not found" branch set `updateError` but left `updateQueue` populated and `signingUpdate` unset, so `signSheetDismissed` had nothing to resume the batch from.
- **Fix:** That branch now also clears `updateQueue`, matching the `.failed` branch.

### BUG-039: `activeSummary` omitted several non-default options it claimed to list — Fixed 2026-09-03
- **File:** `Rubidium/Core/Signing/SigningOptions.swift:307`
- **Issue:** Skipped `customEntitlementsPath`, `replacementIconPath`, `injectWeakly`, `injectIntoExtensions`, `bundleIdentifier`, `displayName` and `bundleVersion` — exactly the settings that most change the outcome.
- **Fix:** Added all of them to `activeSummary`.

### BUG-040: A failed password write could orphan the signing key in the Keychain — Fixed 2026-09-03
- **File:** `Rubidium/Core/Certificates/KeychainStore.swift:56`
- **Issue:** `store` wrote the key, password and certificate with no rollback; only the caller's profile-file failure path cleaned up the Keychain.
- **Fix:** Wrapped the three writes in a `do/catch` that calls `delete(account:)` (removing all three services) before rethrowing.

### BUG-041: A downloaded IPA was copied rather than moved into the Library — Fixed 2026-09-03
- **File:** `Rubidium/Core/Storage/LibraryStore.swift:116`
- **Issue:** `importIPA` always used `copyItem`, doubling peak disk use even for a file `AppDownloader` already owned exclusively and deleted immediately after.
- **Fix:** Added `moveIfPossible: Bool = false` to `importIPA`; `AppDownloader.download(...)` passes `true`. Security-scoped Files picks still copy, since moving would remove the user's original file.

### BUG-042: A malformed Range header was accepted instead of rejected — Fixed 2026-09-03
- **File:** `Rubidium/Core/Install/LocalHTTPSServer.swift:455`
- **Issue:** `Int64(endText) ?? (totalSize - 1)` treated an unparseable end the same as an empty (to-EOF) one.
- **Fix:** Empty `endText` still means to-EOF; a non-empty, unparseable `endText` now returns `nil` (rejected) instead.

### BUG-043: `locateAppBundle` picked arbitrarily when Payload held more than one `.app` — Fixed 2026-09-03
- **File:** `Rubidium/Core/Signing/SigningService.swift:375`
- **Issue:** `entries.first(where:)` over an unspecified directory order.
- **Fix:** Now counts matching entries and throws a new `SigningError.multipleAppBundles` when there is more than one, instead of picking nondeterministically.

### BUG-044: User-facing strings still pointed at a certificate import that was removed — Fixed 2026-09-03
- **Files:** `Rubidium/Core/Install/TLSIdentityStore.swift:56`, `Rubidium/Core/Install/BackloopProvisioner.swift:42`
- **Issue:** Both described a manual `.p12` import flow that `InstallationSettingsView` no longer has.
- **Fix:** Rewrote both to describe what is actually available — retrying, and checking connectivity to backloop.dev.

### BUG-045: Dead API left behind by the backloop-only rewrite — Fixed 2026-09-03
- **File:** `Rubidium/Core/Install/TLSIdentityStore.swift:163`
- **Issue:** `removeBundle()`, `TLSIdentityError.hostnameMissing` and `trimmedHostname` had no real purpose; the header comment on `BackloopProvisioner` still described a certificate-import override that no longer exists.
- **Fix:** Deleted `removeBundle()` and `hostnameMissing`. Renamed `trimmedHostname` to `hostname` at its three call sites (`InstallCoordinator.swift` ×2, `InstallDiagnostics.swift`) and removed the property. Removed the stale header sentence.

### BUG-046: The backloop certificate was documented as rotating weekly; it does not — Fixed 2026-09-03
- **File:** `Rubidium/Core/Install/BackloopProvisioner.swift:119`
- **Issue:** Comment claimed weekly rotation; the live certificate's `notAfter` is over a year out.
- **Fix:** Corrected the comment to state the real observed validity while keeping the cache-policy justification (a revoked certificate must still never be served from cache).

### BUG-047: Discover's comment contradicted what the view actually recomputed — Fixed (auto-resolved by BUG-016/BUG-023, verified 2026-09-03)
- **File:** `Rubidium/Features/Discover/DiscoverTab.swift:65`
- **Fix:** With BUG-016 and BUG-023 fixed, `hero`, `chartToppers` and the category buckets all now live in the cached, revision-driven `rebuildDerived()`, so the comment's claim is true again.

### BUG-025: The IDTTS scanner is unreachable — Fixed 2026-09-12
`Rubidium/Core/Signing/IDTTSScanner.swift` and every reference to it were deleted during the Discover rework. Verified: no file, no symbol, no call site.

### BUG-048: The update checker can never match a modded build — Fixed 2026-09-12
- **File:** `Rubidium/Core/Sources/UpdateChecker.swift:115`
- **Issue:** `narrow(_:to:)` filtered candidate listings with `$0.app.name == app.displayName`. Those strings come from different places — the repository's listing name versus the name inside the IPA's Info.plist — so no modded build could ever match, and no update was ever offered for one.
- **Fix:** `updates(installed:catalog:listingNames:)` now takes the recorded listing names, and `narrow` matches against the set of `{listing name, display name}`, keeping the fall-through for an install that has neither. `InstalledTab.refreshUpdates()` builds that table from the Library's `sourceAppName`.

### BUG-049: A failed sign registration deletes the original it was signing — Fixed 2026-09-12
- **File:** `Rubidium/Core/Storage/LibraryStore.swift:247`
- **Issue:** `registerSigned` deleted the unsigned original from inside a `defer`, which also runs when `insert(...)` throws — destroying the downloaded IPA on a path where no signed copy was ever created.
- **Fix:** The deletion moved out of the `defer` and onto the success path, after the insert returns.

### BUG-050: Discover's rails keep showing the first set of apps they were given — Fixed 2026-09-12
- **File:** `Rubidium/Features/Discover/PagedRail.swift:109`
- **Issue:** The cached `columns` rebuilt only `.onChange(of: items.count)`, and every rail is a fixed-size window over a re-sorting list — the membership changes while the count does not.
- **Fix:** The rebuild now keys on `items.map(\.id)`, so a re-sort rebuilds the columns even when the window's size is unchanged.

### BUG-051: Featured apps published on a channel suffix drop out of the hero rail — Fixed 2026-09-12
- **File:** `Rubidium/Core/Sources/SourceStore.swift`
- **Issue:** `featured(from:featuredIDs:limit:)` looked nominations up by raw bundle identifier, so a repository that nominates `com.example.app` while publishing `com.example.app.beta` matched nothing.
- **Fix:** The lookup table is keyed on `Self.canonicalIdentifier(...)`, and each nomination is canonicalised before both the lookup and the `seen` insertion — the same rule the rest of the store already uses to decide what counts as the same app.

### BUG-052: A second download of the same listing strands the first caller forever — Fixed 2026-09-12
- **File:** `Rubidium/Core/Sources/AppDownloader.swift`
- **Issue:** Starting a second download for a record whose waiter continuation was already stored overwrote that continuation, and the first caller's `withCheckedContinuation` never resumed.
- **Fix:** The existing waiter is removed and resumed with `.cancelled` before the new one is stored.

### BUG-053: A cancelled queue's task clears the flags of the run that replaced it — Fixed 2026-09-12
- **File:** `Rubidium/Core/Install/InstallQueue.swift:150`
- **Issue:** A cancelled run reaches its `defer` minutes later, by which time another run may have started; clearing `isRunning`/`currentID`/`run` unconditionally reported a live queue as idle and re-opened the mutating entry points.
- **Fix:** A `generation` counter is bumped per `start` and by `cancel()`, and the `defer` clears the flags only when its generation is still the live one — written as an `if`, since `return` cannot transfer control out of a `defer`.

### BUG-054: "It will be imported on the next launch" deletes the file instead — Fixed 2026-09-12
- **File:** `Rubidium/Core/Sources/AppDownloader.swift`
- **Issue:** `finish` reported that message and then called `fileAway`, which deletes the temporary file when no library is attached — so the file the message promised was already gone.
- **Fix:** `finish` guards on the library being present and returns before `fileAway`, leaving the downloaded file where the next launch can find it.

### BUG-055: A per-app accent survives onto the next app — Fixed 2026-09-12
- **File:** `Rubidium/App/Theme/DynamicAccent.swift:65`
- **Issue:** `resolve()` returned early when `IconPalette` produced no colour, leaving `sampled` at the previous app's value. Rows are reused as Discover's rails re-sort, so one app's Get button wore another app's colour.
- **Fix:** `sampled` is assigned unconditionally — the resolved colour, or `nil`, which falls back to the environment's accent.

### BUG-056: Unified Install hides every signed copy but the newest — Fixed 2026-09-12
- **File:** `Rubidium/Core/Storage/LibraryStore.swift`
- **Issue:** `unifiedItems` paired each unsigned original with one signed copy and dropped the rest, so a signed app whose original was deleted vanished from the Library entirely.
- **Fix:** The signed copies that were not paired are carried through alongside the paired rows, and the combined list is sorted by creation date.

### BUG-057: Sources shows a blank screen when every source is switched off — Fixed 2026-09-12
- **File:** `Rubidium/Features/Sources/SourcesTab.swift:34`
- **Issue:** The screen branched on `sources.sources.isEmpty` while the list renders the *enabled* sources, so switching them all off left Dumb Mode's main screen blank — nothing to read and nothing to tap.
- **Fix:** A third branch renders an "Every Source Is Switched Off" state. Two things were found while verifying it and fixed with it: the switches lived behind Discover's globe button, which Dumb Mode replaces, so they were unreachable in that mode — SourcesTab now carries its own Manage Sources button — and both empty states now offer the action that resolves them. The tab's two `.sheet(isPresented:)` modifiers were merged into one `.sheet(item:)`, since a second sheet on the same view is shadowed by the first.

### BUG-058: The merge prompt outlives the mode that justified it — Fixed 2026-09-12
- **File:** `Rubidium/Features/Settings/BehaviourView.swift:56`
- **Issue:** `onChange` returned early when the toggle went off without clearing `pendingMerge`, leaving an irreversible "merge and delete the originals" confirmation on screen for a mode that was no longer on.
- **Fix:** Switching the toggle off clears `pendingMerge`.

### BUG-059: `InstallQueue.append` is unguarded, and unused — Fixed 2026-09-12
- **File:** `Rubidium/Core/Install/InstallQueue.swift`
- **Issue:** Unlike `replace`, `remove` and `clear`, `append` had no `isRunning` guard. `start` iterates the entries array as it stood when the loop began — it is a value type — so an appended entry would never be visited and would sit at `.waiting` while `remaining` kept counting it.
- **Fix:** `append` is guarded like its siblings.

### BUG-060: Cancelling a download that has no task strands its caller — Fixed 2026-09-12
- **File:** `Rubidium/Core/Sources/AppDownloader.swift`
- **Issue:** `cancel(_:)` relied on the URLSession task's completion handler to resume the waiter, so cancelling a record whose task had not been created yet left the caller suspended forever.
- **Fix:** `cancel(_:)` resumes the waiter itself.

### BUG-061: The dominant listing name is computed across repositories, then applied per repository — Fixed 2026-09-12
- **File:** `Rubidium/Core/Sources/ModCatalog.swift:299`
- **Issue:** The name-frequency count ran over every listing in scope while the grouping key is per repository, so a mod's name could win the global count and cause its own entries to be relabelled with publisher handles while the genuinely generic listing kept its name.
- **Fix:** The frequency table is keyed by repository, and each entry is compared against its own repository's dominant name.

### BUG-062: The Rubidium icon swatch is not the Rubidium icon's colour — Fixed 2026-09-12
- **File:** `Rubidium/App/Theme/AppIconOption.swift:41`
- **Issue:** The picker's swatch was drawn from the paired accent. For Rubidium those differ — the icon's ground is a deep maroon, the accent is the app's fixed red — so the first swatch did not look like the icon it installs.
- **Fix:** `AppIconOption` carries the ground colour separately, read from each icon bundle's `icon.json` fill, and the swatch uses it. Verified on device: the Rubidium swatch now matches its artwork, and the other six are unchanged.

### BUG-026: The App Store reviews pipeline is fully dead — Fixed 2026-09-12
- **File:** `Rubidium/Core/Sources/AppCategoryStore.swift:107`
- **Issue:** `ensureResolvingReviews(bundleIdentifier:)` had no caller, and neither did `AppCategoryLookup.reviews(forTrackId:country:)`, the `reviews` published dictionary, the `ReviewFeed` decoding types, `reviewDateFormatter`, or the `AppStoreReview` model — about 80 lines of networking and parsing nothing could reach.
- **Fix:** Deleted, on the user's instruction. `AppStoreReview`, `ReviewFeed`, `reviewDateFormatter` and `reviews(forTrackId:country:)` are gone from `AppCategoryLookup`; `reviews`, `reviewsInFlight` and `ensureResolvingReviews` are gone from `AppCategoryStore`. The two user-facing strings that promised reviews — Disable App Store Info's footer and `Preferences`' comment — no longer mention them.

### BUG-027: The Delta module has no production caller — Fixed 2026-09-12
- **File:** `Rubidium/Core/Delta/DeltaBuilder.swift:1`
- **Issue:** `DeltaBuilder`, `DeltaPatcher` and `Delta.decode` were referenced only from `RubidiumTests/DeltaTests.swift` — 379 lines shipped and tested but never executed, with `DeltaPatcher`'s header claiming it was "the only half of the delta pipeline that runs on-device," which nothing did.
- **Fix:** Deleted, on the user's instruction: `Rubidium/Core/Delta/` (`DeltaBuilder.swift`, `DeltaPatcher.swift`, `DeltaFormat.swift`) and `RubidiumTests/DeltaTests.swift`. No production code referenced any of it; the only remaining occurrences of the word are `com.rileytestut.Delta` in a bundle-identifier example.

### BUG-028: `DeltaBuilder` degrades to O(n²) over the final block — Fixed 2026-09-12
- **File:** `Rubidium/Core/Delta/DeltaBuilder.swift:57`
- **Fix:** Resolved by BUG-027 — the file is gone.

### BUG-029: `DeltaPatcher` reconstructs the whole file in memory — Fixed 2026-09-12
- **File:** `Rubidium/Core/Delta/DeltaPatcher.swift:26`
- **Fix:** Resolved by BUG-027 — the file is gone.

### BUG-063: The test target has not compiled since the Radioactive removal — Fixed 2026-09-12
- **File:** `RubidiumTests/FlappyWorldTests.swift:15`
- **Issue:** `779f6db` ("Rework Discover, Library and the Get sheet; remove Radioactive") deleted the Radioactive features but left six test files behind that reference them. `FlappyWorld`, `MorseKeyer`, `MorseCode`, `MarketPosition`, `CertificateMarket`, `RansomwarePuzzle`, `TiltMath` and `CarColorPatcher` have no definition anywhere in `Rubidium/`, so the test target failed to build — which means no test in it had run since that commit, including the ones covering the install pipeline and the update checker. The exact cross-file inconsistency this report's taxonomy names as the most common failure mode, and it hid itself by breaking the thing that would have caught it.
- **Trigger:** `xcodebuild test` on any commit from `779f6db` onward: `cannot find type 'FlappyWorld' in scope`.
- **Fix:** Deleted the six orphaned files — `CarColorPatcherTests`, `CertificateMarketTests`, `FlappyWorldTests`, `MorseCodeTests`, `RansomwarePuzzleTests`, `TiltMathTests`. The suite builds and runs again: 121 tests, 0 failures.

### BUG-064: A handoff that never returns leaves the app unable to install anything — Fixed 2026-09-12
- **File:** `Rubidium/Core/Install/InstallCoordinator.swift:159`
- **Issue:** Both install entry points guard on `!server.isRunning`, which is `listener != nil`. The listener is torn down in exactly one place: the tail of the grace-period task, after counting down 25 one-second sleeps. But handing off to iOS backgrounds Rubidium, and a backgrounded app is suspended once its assertion expires — so the countdown can stop partway and never run its tail. The listener then stays open for the rest of the app's life, and every later install is refused with "Another install is still in progress. Wait for it to finish or fail before starting a new one." Nothing in the UI reports that the server is up or offers to stop it.
- **Trigger:** Hand off an install and leave the device — lock it, or simply do not return to Rubidium — until the app is suspended. Then try to install anything.
- **Impact:** The app reaches a dead end it cannot leave: no install can ever succeed again, with a message that describes a state the user cannot see, verify, or clear. Force-quitting is the only cure, and nothing tells them that. Observed on device: an install refused instantly with this message while nothing was installing; after a force-quit, the identical action signed and handed off in about five seconds.
- **Fix:** The grace period is now driven by a wall-clock deadline rather than by counting sleeps, so time spent suspended still counts. A new `reconcileServing()` tears down a server whose deadline has passed, or one whose owning job is gone — tracked by `servingJobID` — and it runs on every `UIApplication.didBecomeActiveNotification` as well as immediately before both guards. A stale listener is therefore recovered from rather than inherited, while an install genuinely in flight still blocks a second one.
- **Note:** This was the first thing the codebase did that no `scenePhase`, `applicationState` or activation observer existed to catch; the notification subscription added here is the app's first.

### BUG-066: An install is recorded before anything is installed — Fixed 2026-09-12
- **File:** `Rubidium/Core/Install/InstallCoordinator.swift:319`
- **Issue:** `installed.record(...)` ran immediately after the handoff, on the reasoning that "the handoff is the last thing this app can observe", so the Installed tab listed apps iOS never installed. Confirmed on device during the BUG-065 run: Installed showed `YouTube · com.kebap.app.test · 21.36.6 · 94d left` for an app that was not on the Home Screen. Anything built on that list inherited the error — a rollover would re-sign and re-prompt for apps that were never there.
- **Fix:** An install record now carries `confirmedAt`, and the row goes in unconfirmed. When the serving window closes, `reportDelivery(to:)` resolves it against what the local server actually saw: payload bytes read means the record is confirmed; no manifest request at all is positive evidence of a non-install, so the record is withdrawn; a manifest fetched with nothing read leaves it unconfirmed, because iOS may still have taken it. The row shows "unconfirmed" in the Installed list until then, and the list's footer says what that means.
- **Deliberately not done:** update and re-sign flows still act on unconfirmed rows. Skipping them was the original suggestion and it is the wrong trade: confirmation only happens if Rubidium is still scheduled when the transfer ends, so a genuinely installed app can stay unconfirmed forever, and hiding it would quietly stop offering its updates. Unconfirmed means "not corroborated", not "not installed" — only a withdrawn row claims the latter.
- **Migration note:** `confirmedAt` is a new *optional* attribute. The Core Data model is built in code, so any change to it changes the entity's version hash, and the stack's inference has no chance against a rename — which cost an existing store once already, see BUG-003. Additive optional attributes are exactly what lightweight migration does handle; verified by installing over an existing simulator store and confirming the Library still held its rows afterwards.

### BUG-065: A handoff reports success when nothing installs — Closed 2026-09-12, not a defect
- **File:** `Rubidium/Core/Install/InstallCoordinator.swift:300`
- **Reported:** An install reported "Handed off to iOS" and produced no system install prompt and no app: the grace period counted its full 25 seconds down and nothing arrived on the Home Screen. Observed on an iPhone 11 driven through iPhone Mirroring with a 94-day certificate.
- **Finding:** **iPhone Mirroring suppresses the OTA install prompt.** The same install run on the phone directly behaves correctly. Nothing in the app, the manifest or the local server was at fault, and the handoff was doing exactly what it claimed.
- **Consequence for testing:** the install path cannot be exercised through iPhone Mirroring at all, and the simulator has no OTA install machinery behind `itms-services://` either. Anything touching sign → serve → hand off has to be run on the phone in hand, or on a deployed debug build with its log read afterwards. Worth knowing before the next person spends an afternoon on it.
- **Kept anyway:** the instrumentation added while chasing this stays. `LocalHTTPSServer` records what iOS actually fetched (`Delivery`: manifest requests, payload requests, bytes sent) and `InstallCoordinator.reportDelivery(to:)` writes it onto the job when the window closes. That was written to answer this question, but it earns its place regardless — it is what turns a real failed install from "Handed off to iOS" into a stated failure, and it is what BUG-066's confirm-or-withdraw logic runs on.
