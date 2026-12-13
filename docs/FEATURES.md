# Features

What Rubidium does and how finished each part is.

- **Shipped**: built and in the app
- **Partial**: works, with the gap described
- **Planned**: not built yet

## Finding apps

| Feature | Status | Notes |
|---|---|---|
| Repositories | Shipped | AltStore and SideStore formats. Add, reorder, refresh, remove |
| Discover | Shipped | Featured cards, shelves and category chips. With no repository, it offers a button that adds one |
| Category order and visibility | Shipped | Settings › Discover Categories |
| Search | Shipped | Suggested apps, category tiles, recent searches |
| App pages | Shipped | Screenshots, version history, privacy details, App Store ratings |
| Choosing between builds | Shipped | Pick a version, then a build. The last source used is remembered |
| Filters and sorting | Shipped | Rules saved as presets |
| Get | Shipped | Downloads into Library. The button then becomes Sign for that exact listing and opens signing |
| Background downloads | Shipped | Continue while Rubidium is closed |

## Signing

| Feature | Status | Notes |
|---|---|---|
| Certificate import | Shipped | `.p12`, PEM or bare private key, with a provisioning profile |
| Expiry warnings | Shipped | In the app, and as notifications two days and twelve hours before |
| App ID budget | Shipped | Estimates the weekly limit on free accounts from what Rubidium installed |
| Signing options | Shipped | Global defaults, presets and per-app settings |
| Entitlements | Shipped | View, compare, or replace with your own file |
| Tweaks | Partial | `.dylib` and `.deb`, in a chosen order, plus a hosted catalogue. `.deb` files compressed with bzip2 are rejected, and large ones freeze the app while they unpack ([#6](https://github.com/phanxne/Rubidium/issues/6)) |
| ElleKit swap | Shipped | Replaces a CydiaSubstrate the app already contains |
| Signing logs | Shipped | Can be exported |

## Installing

| Feature | Status | Notes |
|---|---|---|
| Fully Local | Shipped | Everything stays on the device. Needs Wi-Fi and a one-time trust step |
| Semi Local | Shipped | Needs a manifest endpoint that you run |
| Diagnostics | Shipped | Tests each step of the install path separately |
| Install queue | Shipped | Downloads and signs everything first, then shows the prompts one at a time |
| Simulator installs | Shipped | For development only, through `Tools/sim-installd`. Apps that need libraries the simulator lacks install but do not open |

## After installing

| Feature | Status | Notes |
|---|---|---|
| Library | Shipped | Import, sign, install and export. An app that is both imported and signed takes two rows ([#5](https://github.com/phanxne/Rubidium/issues/5)) |
| Installed | Partial | iOS gives no full list, so detection is best effort. The empty screen offers the next step: Library, Discover or adding a repository |
| Updates | Shipped | Matched by repository and listing, one at a time or all together |
| Re-sign after a certificate change | Shipped | Uses the kept originals |
| Signing ahead in the background | Partial | Only while the device is unlocked, and only for apps whose original was kept |

## The app itself

| Feature | Status | Notes |
|---|---|---|
| Appearance | Shipped | Accent colours and alternate app icons |
| Storage management | Shipped | |
| Get Started | Shipped | Shown once on first launch: add a repository, import a certificate, set up installing. Each step can be skipped, and the list stays in Settings until all three are done |
| Public release | Shipped | An unsigned IPA on GitHub Releases for every version tag, built by GitHub Actions from the tag |
| Licences | Shipped | Settings › About › Licences shows the full texts for Rubidium, zsign and OpenSSL |
