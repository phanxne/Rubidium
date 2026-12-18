# Changelog

Changes that people using Rubidium would notice. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed

- Library shows one row per app instead of separate Signed and Imported rows. Each row says whether the app is signed, warns when its certificate has expired or been removed, and its button is the next step: Install when the signed copy is ready, Sign when it isn't. Swipe or touch and hold a row to sign it again, export the signed IPA or delete it. Deleting an app that has both an imported IPA and a signed copy asks first.

### Security

- A newly created on-device certificate authority can only vouch for `localhost`, `.local` names and local-network addresses, so a copy of its key is useless against public sites. An authority you already trust is left as it is, so installs keep working.

### Fixed

- Typed search lists the closest matches first - an exact name, then a name that starts with the term, then a word in the name, the developer, the subtitle and the description - instead of newest first. Newer listings only break ties.
- Apps that were signed but never installed no longer take the place of installed apps in detection on the Installed tab.
- Importing a large tweak no longer freezes the app while it unpacks. The import button shows progress until it is done.

## [0.1.0] - 2026-12-13

The first release. [docs/FEATURES.md](docs/FEATURES.md) has the full list of what Rubidium does.

### Added

- Sign IPAs on the device with your own certificate, imported as a `.p12`, a PEM file or a bare private key.
- Install signed apps without a computer. Fully Local keeps everything on the device; Semi Local uses a manifest endpoint you run.
- Discover, Search and app pages laid out like the App Store, filled from the AltStore and SideStore repositories you add.
- Filters and sorting for app lists, saved as presets you can edit.
- Updates for installed apps, matched to the repository and listing they came from.
- Re-sign everything after replacing a certificate, with reminders before one expires.
- Tweak injection from `.dylib` and `.deb` files or from the tweak catalogue.
- Installation diagnostics that name the step that is failing.
- A Get Started list on first launch that leads through adding a repository, importing a certificate and setting up installing. Any step can be skipped, and the list stays in Settings until all three are done.
- Empty Discover and Installed screens offer a button for the next step.
- Settings › About › Licences shows the full licence texts of Rubidium, zsign and OpenSSL.

### Changed

- Rubidium is licensed under GPL-3.0.
- Fully Local uses a certificate made on your device that you trust once. It no longer needs a domain or a purchased certificate.
- Semi Local has no default endpoint, so nothing contacts a third party until you set one.
- The screens for adding and managing repositories say repositories instead of sources. Dumb Mode's Sources tab keeps its name.

### Fixed

- The repositories sheet no longer goes blank after the last repository is deleted.
- After Get downloads an app, its button changes to Sign and opens signing, instead of going back to Get as if nothing happened.
- Signing logs no longer contain stray colour codes such as `[33m`.
- The app no longer holds up its first screen at launch while it reads saved App Store details.
- 63 problems found in a full review of the code, including three that could crash the app or let a malicious IPA write outside its folder.
- Tapping a row inside a sheet, such as a repository in Repositories or a link while preparing to sign, opens its page again. On iOS 26 and later these taps did nothing.
- Pulling to refresh and then opening a sheet no longer shows a "Refresh failed: cancelled" alert.
- Text no longer gets cut off at the largest accessibility text sizes on app rows, app pages, Library, Installed, Settings, Certificates, Repositories, the certificate import sheet and the sign sheet. Rows that showed a title and a value side by side now put the value under the title at those sizes.
- Bundle identifiers that wrap now break after a dot instead of being hyphenated mid-word, so a wrapped identifier still reads as itself.
- The Installation settings explanation shows formatted text instead of literal backticks.
- Certificate names in the sign sheet's certificate list are drawn in the normal text colour instead of the accent colour.
- Icons that were blank on older iOS versions now show: the Discover tab and its empty screen on iOS 17 and earlier, and the Installed tab, repository buttons, the Injector row, the Gold unlock badge and the Kids category on iOS 15.
- The example address in the Add Repository and Semi Local endpoint fields is grey placeholder text instead of a blue link that looked already filled in.
- Installed no longer shows an empty "Installed" heading when the only apps it found are ones Rubidium did not install.
- Icon-only buttons are named for VoiceOver.
- The search field on the Search tab is always shown, instead of hiding until the list is pulled down.
- The install sheet opens as soon as Sign and Install is tapped and shows each signing step, instead of a greyed-out button until the whole run is over.
- The descriptions under the open source credits in About are grey instead of the accent colour.

[Unreleased]: https://github.com/phanxne/Rubidium/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/phanxne/Rubidium/releases/tag/v0.1.0
