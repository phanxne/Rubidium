# Decisions

Choices that shape Rubidium, newest first. Add new entries at the top and leave old ones as they are. If a decision is replaced, add a new entry and note "Replaced by" with its date on the old one.

## 2026-12-16: The on-device certificate authority is limited by name constraints

**Decision:** a new root is created with a critical name-constraints extension that permits `localhost`, `.local` names, loopback, private and link-local ranges, carrier-grade NAT and the IPv6 local ranges. A root made earlier is kept as it is.
**Why:** the root is trusted by hand and its key sits on the device, so a stolen copy should not be able to vouch for a public site. iOS enforces the constraints, which the tests confirm on iOS 17.5 and 27.
**Rejected:** replacing existing roots, which would make everyone trust a new one in Settings. Constraining names but not addresses, which leaves public addresses open. A public address can no longer be served over HTTPS, but the system installer refuses a bare address anyway.

## 2026-12-14: A marker slot is held only once the install is recorded

**Decision:** signing writes a marker scheme into the app but only notes the slot as pending. Recording the install makes the app its holder. New apps take a free slot, then the oldest pending one, then one whose holder has never been seen installed. An app that is forgotten, withdrawn or found deleted goes back to pending, so the same signed IPA is still found if it is installed later.
**Why:** an app signed and never installed held a slot, and random bundle identifiers make a new one on every signing.
**Rejected:** choosing the slot at install time, which would mean signing again, because the scheme is part of the signed Info.plist.

## 2026-12-13: Library has one row per app

**Decision:** Library groups each imported IPA with every copy signed from it, by the original each signed copy records, and shows that as one row. The row shows the newest signed copy's name and icon, a status line (Signed, Not signed, Certificate expired, Certificate removed, File missing) and one button for the next step. Older signed copies and signed copies whose original was deleted stay inside an entry, so nothing becomes unreachable. Unified Install now only changes the button: Install for every app, signing on the way.
**Why:** an app that had been signed appeared twice, under Signed and Imported, and a person had to work out which row to tap.
**Rejected:** grouping by bundle identifier, which would fold separately curated mods of one app into one row. Hiding the original once a signed copy exists, which is what a re-sign after a certificate expires needs.

## 2026-12-13: Releases are unsigned IPAs built by GitHub Actions from the tag

**Decision:** pushing a tag such as `v0.1.0` runs `.github/workflows/release.yml`, which builds that tag on GitHub's Xcode 27 image with `Tools/build-ipa.sh` and creates the release with the IPA, its SHA-256 and the version's changelog section. The IPA is not signed. zsign's `__FILE__` paths are cut down to repository-relative ones with `-fmacro-prefix-map`, and the build script fails if the binary still contains the checkout's path. The app ships the full licence texts of Rubidium, zsign and OpenSSL under About › Licences.
**Why:** a release built on a developer's Mac carries that Mac's paths, which name the person who built it, and can't be traced back to a commit. Built from the tag, anyone can see what went into it. Rubidium's users already sideload, and every sideloader signs an IPA with the user's own certificate, so a signature from us would be replaced anyway. GPL-3.0, MIT and Apache-2.0 all ask for their text to travel with binary copies.
**Rejected:** a signed IPA, which would need a certificate in CI and is re-signed on install regardless. A fake signature with `ldid`, which only helps TrollStore. Attaching a locally built IPA by hand.

## 2026-12-12: Symbols newer than iOS 15 go through one stand-in table

**Decision:** any SF Symbol added after iOS 15 is written as `CompatibleSymbol.name("…")`, which returns the symbol where the running iOS has it and an older stand-in where it doesn't. `CompatibleSymbolTests` reads the app's source and fails on any symbol written straight into `systemName:`, `systemImage:` or `icon:` that the test's iOS cannot draw, so running the tests on the oldest installed runtime catches a new one.
**Why:** a missing symbol draws nothing at all. The Discover tab had no icon on iOS 17, and seven more symbols were blank on iOS 15, none of which showed on the current simulator.
**Limits:** iOS 15 and 16 runtimes are not installed, so the stand-ins were checked against the availability list that ships with the SF Symbols app.
**Rejected:** `#available` at every call site, which repeats the same version check in a dozen places and is easy to forget.

## 2026-12-12: Views never read UIKit window geometry while drawing

**Decision:** nothing called from a SwiftUI `body` reads `UIWindow` or `UIScreen` layout values such as `safeAreaInsets`. The Installed tab's device symbol, which depends on the device's shape, is worked out once in `onAppear` and kept in state.
**Why:** reading `safeAreaInsets` during a body update makes UIKit lay out in the middle of SwiftUI's update. On iOS 26 and later, after that every push inside every sheet did nothing: tapping a repository in Repositories or a link in the sign sheet left the row highlighted and the page unchanged. Reading the window list or the key window alone was harmless; only the geometry read broke it.
**Rejected:** caching the value in a static on first read. The first read still happened inside a body.

## 2026-12-12: Identifiers wrap at dots, except where they can be copied

**Decision:** bundle identifiers shown as plain text use `Text(identifier:)`, which joins the letters of each part so lines break only after a dot. Text that can be selected and copied keeps the plain string.
**Why:** at large text sizes the system hyphenated identifiers, so `com.example.app` could read as `com.exam-ple.app`, which is a different identifier. The joining characters are invisible but would be copied along with the text, so selectable text cannot use them.
**Rejected:** shrinking identifiers to fit on one line, which makes them unreadable at the sizes where people need them most.

## 2026-12-12: First run is a checklist, not a tour

**Decision:** first launch shows a Get Started sheet listing the three things Rubidium needs: a repository, a certificate and a way to install. Each row opens the screen that does it, and any can be skipped. The sheet appears once, only when nothing is set up yet, and the list stays at the top of Settings until all three are done. Empty Discover and Installed screens each offer one button for the next step. The screens for adding and managing repositories call them repositories, not sources. Dumb Mode's Sources tab keeps its name.
**Why:** a sideloader can do nothing until all three exist, and a person who already knows that should not be made to sit through pages. The checklist reflects the real state, so it is also useful after the first launch.
**Rejected:** a paged welcome tour, which teaches nothing that the checklist doesn't and cannot be skipped one step at a time. Showing the sheet on every launch until setup is done, which nags.

## 2026-12-09: sim-installd accepts what zsign produces

**Decision:** sim-installd accepts an app whose bundle identifier differs from the profile's App ID, and checks an extension without its own profile against the app's. An app that installs but quits on launch counts as installed, with the reason shown.
**Why:** iPhones install apps whose identifier differs from the App ID, and signing many apps with one profile depends on it. Apps built for a phone can need libraries the simulator lacks, which says nothing about the signature.
**Limits:** installing extensions without their own profile is not yet confirmed on a phone ([#9](https://github.com/phanxne/Rubidium/issues/9)).

## 2026-12-09: GPL-3.0 licence

**Decision:** Rubidium is licensed under GPL-3.0.
**Why:** anyone who distributes a changed version has to share their source too.
**Rejected:** MIT, which allows closed-source copies. No licence, which would leave nobody able to reuse the code legally.

## 2026-12-09: Public repository, with `main` always current

**Decision:** the repository is public. Work happens on short branches that merge into `main` once they build and pass tests.
**Why:** the public page should show the app as it is. `main` had fallen 158 commits behind a long-lived branch.
**Rejected:** a `main` that moves only on releases.

## 2026-12-09: Direction in files, tasks in Issues

**Decision:** `ROADMAP.md` holds direction, GitHub Issues hold every open task and bug, and `bugs.md` is a record of fixed ones. The files are updated in the same commit as the change they describe.
**Why:** each item has one home, so the copies can't disagree.
**Rejected:** keeping open bugs in both a file and Issues. Updating the files in occasional batches.

## 2026-12-07: Test in the simulator with a stand-in installer

**Decision:** everyday testing runs in the simulator. `Tools/sim-installd` checks each signed IPA as a phone would and installs it with `simctl`. These runs use Release builds.
**Why:** the simulator cannot install IPAs itself, and testing every change on a phone is slow. Debug builds take seconds to load before the app starts, which hides real launch problems.
**Limits:** a real over-the-air install and certificate trust still have to be tested on a phone.

## 2026-11-26: Match the App Store by measuring it

**Decision:** sizes and spacing come from measurements of the App Store on a phone, taken with `Tools/design-diff`.
**Why:** matching by eye kept producing layouts that were nearly right.
**Rejected:** copying from screenshots by eye.

## 2026-10-26: Detect installed apps with marker URL schemes

**Decision:** each signed app is given one of a fixed set of URL schemes that Rubidium can ask iOS about.
**Why:** iOS does not give a sideloaded app the list of installed apps, and the installer never reports back.
**Limits:** iOS honours 50 declared schemes, so the slots are reused.
**Rejected:** relying only on the private installed-app list. It is still tried first, but it often returns nothing.

## 2026-10-25: No default Semi Local endpoint

**Decision:** Semi Local does nothing until you enter a manifest endpoint. `Tools/manifest-endpoint` is one you can deploy yourself.
**Why:** the endpoint sees which apps you install and your device's local address. Nobody should send that to a third party without choosing to.
**Rejected:** shipping with someone else's endpoint as the default.

## 2026-10-19: Fully Local uses a certificate authority made on the device

**Decision:** Rubidium creates its own root certificate, which you trust once, and serves installs from the device's `.local` name.
**Why:** it needs no domain, no purchased certificate and no outside server.
**Learned:** the system installer refuses a bare IP address even when Safari accepts it, and iOS has to be allowed to ask for Local Network access.
**Rejected:** a shared public certificate for a name that points at the device.

## 2026-09-12: Delete code nothing uses

**Decision:** two modules that nothing called were deleted instead of finished.
**Why:** four open bugs existed only inside them.

## From the start

These predate this file.

- **zsign does all signing.** Rubidium contains no Mach-O or code-signature code of its own. Getting that wrong produces apps that fail in ways that are hard to trace.
- **The Core Data model is written in code**, so the compiler checks it. A model file fails only at runtime.
- **Repository data is decoded by hand.** Real repositories differ from the documented format, and one bad entry must not lose the rest.
- **Signing keys can only be read while the device is unlocked.** This limits background signing, and that is accepted to protect the key.
- **No telemetry.**
