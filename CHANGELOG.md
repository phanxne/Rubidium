# Changelog

Changes that people using Rubidium would notice. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

Nothing has been released yet, so this section covers everything the first version will contain. [docs/FEATURES.md](docs/FEATURES.md) has the full list.

### Added

- Sign IPAs on the device with your own certificate, imported as a `.p12`, a PEM file or a bare private key.
- Install signed apps without a computer. Fully Local keeps everything on the device; Semi Local uses a manifest endpoint you run.
- Discover, Search and app pages laid out like the App Store, filled from the AltStore and SideStore repositories you add.
- Filters and sorting for app lists, saved as presets you can edit.
- Updates for installed apps, matched to the repository and listing they came from.
- Re-sign everything after replacing a certificate, with reminders before one expires.
- Tweak injection from `.dylib` and `.deb` files or from the tweak catalogue.
- Installation diagnostics that name the step that is failing.

### Changed

- Rubidium is licensed under GPL-3.0.
- Fully Local uses a certificate made on your device that you trust once. It no longer needs a domain or a purchased certificate.
- Semi Local has no default endpoint, so nothing contacts a third party until you set one.

### Fixed

- After Get downloads an app, its button changes to Sign and opens signing, instead of going back to Get as if nothing happened.
- Signing logs no longer contain stray colour codes such as `[33m`.
- The app no longer holds up its first screen at launch while it reads saved App Store details.
- 63 problems found in a full review of the code, including three that could crash the app or let a malicious IPA write outside its folder.
