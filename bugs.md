# Bug Report — Rubidium — 2026-09-02 (fixes applied 2026-09-03)

**Scope:** `Rubidium/` — the 109 authored Swift files (23,787 lines). `Vendor/` (zsign, OpenSSL, minizip), `build/`, `graphify-out/` and `.git` are excluded as third-party or generated. `RubidiumTests/` was read only as evidence of what production code is reachable, not audited for its own defects.

**Not covered by this pass:** the Radioactive joke-feature views (`MotionRituals.swift`, `AudioRituals.swift`, `FlappySign.swift`, `CertificateMarketScreen.swift`), `EntitlementsView.swift`, `SettingsTab.swift` and `LibraryTab.swift` were not read line by line. Everything on the browse → download → sign → install → update path was.

## Summary
- Critical: 0 open, 5 fixed
- Intermediate: 0 open, 18 fixed
- Normal: 5 open, 19 fixed

42 of 47 findings are fixed and verified: full rebuild, all 197 `RubidiumTests` passing, and a clean simulator launch on the existing on-disk store (confirms the Core Data schema change introduced mid-fix did not trigger a migration wipe). The 5 remaining open findings (BUG-025 through BUG-029) are dormant dead-code and are left for a product decision — restore, wire up, or delete — rather than fixed silently, since none of the three options is a "bug fix" in the sense this pass covers.

Three of the five Critical findings were the same underlying mistake — treating a bundle identifier as if it identified an app — repeated in three places. That assumption is false for this app's entire domain: `com.burbn.instagram` alone is carried as 38 differently-named mods across the added repositories. The update checker was already hardened against it; the download and library paths were not.

---

## 🔴 Critical

_(none open)_

## 🟡 Intermediate

_(none open)_

## 🟢 Normal

### BUG-025: The IDTTS scanner is unreachable
- **File:** `Rubidium/Features/Sources/AppDetailView.swift:111`
- **Issue:** The call site is commented out ("idttsSection hidden temporarily during the App Store layout pass"). `idttsSection`, `idttsReportView`, `runIDTTSScan`, the three `@State` properties backing them, and all 270 lines of `Rubidium/Core/Signing/IDTTSScanner.swift` have no reachable caller.
- **Impact:** Dead weight that still compiles, still ships, and still looks maintained. Not currently triggered.
- **Suggested Fix:** Restore the section or delete the feature; a commented-out call site is not a decision.
- **Status:** Open — deliberately not restored or deleted in this pass; the existing comment reads as an intentional, temporary hold during a design pass rather than an oversight, and reversing that call is a product decision, not a bug fix.

### BUG-026: The App Store reviews pipeline is fully dead
- **File:** `Rubidium/Core/Sources/AppCategoryStore.swift:107`
- **Issue:** `ensureResolvingReviews(bundleIdentifier:)` has no caller. Neither does `AppCategoryLookup.reviews(forTrackId:country:)`, the `reviews` published dictionary, the `ReviewFeed` decoding types, `reviewDateFormatter`, or the `AppStoreReview` model.
- **Impact:** ~80 lines of unreachable networking and parsing. Not currently triggered.
- **Suggested Fix:** Delete it, or wire it into the detail page it was written for.
- **Status:** Open — same reasoning as BUG-025; wiring it into the detail page is new feature work, not a fix, and deleting a working pipeline the user hasn't asked to remove is out of scope for this pass.

### BUG-027: The Delta module has no production caller
- **File:** `Rubidium/Core/Delta/DeltaBuilder.swift:1`
- **Issue:** `DeltaBuilder`, `DeltaPatcher` and `Delta.decode` are referenced only from `RubidiumTests/DeltaTests.swift`. `DeltaBuilder`'s header acknowledges this for the builder; `DeltaPatcher`'s claims it is "the only half of the delta pipeline that runs on-device," which is not true today — nothing downloads or applies a delta.
- **Impact:** 379 lines shipped and tested but never executed by the app. Not currently triggered.
- **Suggested Fix:** Either finish the download path that consumes deltas or move the module out of the app target; and correct `DeltaPatcher`'s header either way.
- **Status:** Open — finishing the delta-download path is substantial new feature work; deleting a tested module the user may still want is not this pass's call.

### BUG-028: `DeltaBuilder` degrades to O(n²) over the final block
- **File:** `Rubidium/Core/Delta/DeltaBuilder.swift:57`
- **Issue:** Once fewer than `blockSize` bytes remain, `windowLength` shrinks by one each iteration, so `window.length != windowLength` is true every time and a fresh `RollingWindow` is constructed — an O(windowLength) initialiser. The rolling checksum, whose entire purpose is to avoid this, is never used across the tail.
- **Trigger:** Build a delta with the default 64KB block size.
- **Impact:** Roughly 2×10⁹ byte operations for the last block regardless of file size. Dormant — nothing in the app calls `DeltaBuilder` (see BUG-027).
- **Suggested Fix:** Stop the sliding search at `new.count - blockSize` and emit the remainder as one literal run.
- **Status:** Open — left with BUG-027, since fixing perf inside a module nothing calls is not worth doing ahead of the decision on whether the module ships at all.

### BUG-029: `DeltaPatcher` reconstructs the whole file in memory
- **File:** `Rubidium/Core/Delta/DeltaPatcher.swift:26`
- **Issue:** `var result = Data(capacity: Int(parsed.newSize))` accumulates the entire output before writing. The old file is memory-mapped; the new one is not.
- **Impact:** Applying a delta to a 500MB IPA needs 500MB of resident memory and is killed by jetsam — the same constraint `LocalHTTPSServer` streams to avoid ("a 500MB IPA read into memory would be killed by jetsam"). Dormant, per BUG-027.
- **Suggested Fix:** Write ops straight to a `FileHandle` on the output rather than into a `Data`.
- **Status:** Open — left with BUG-027, same reasoning as BUG-028.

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
