# Rubidium

On-device iOS app signer and installer, styled after the App Store. SwiftUI, iOS 15 and later, signing done by zsign through a C bridge.

## Where things are

| File | What it holds | Read it when |
|---|---|---|
| [README.md](README.md) | What the app does, building, architecture, how installing works | You are new to the code |
| [docs/ROADMAP.md](docs/ROADMAP.md) | Direction: Now, Next, Later | Choosing what to work on |
| [GitHub Issues](https://github.com/phanxne/Rubidium/issues) | Every open task and bug (`gh issue list`) | Starting or finishing work |
| [docs/FEATURES.md](docs/FEATURES.md) | Every feature and its status | Before adding or changing a feature |
| [docs/DECISIONS.md](docs/DECISIONS.md) | What was decided, why, and what was rejected | Before proposing a different approach |
| [docs/specs/](docs/specs/README.md) | Specs for big features | Before building something big |
| [docs/bugs.md](docs/bugs.md) | Record of past reviews and fixed bugs | Checking whether a bug is an old one |
| [docs/app-store-comparison.md](docs/app-store-comparison.md), [docs/appstore-metrics.md](docs/appstore-metrics.md) | How the App Store looks, measured | Doing interface work |
| [CHANGELOG.md](CHANGELOG.md) | Changes users notice | A change ships |

## Keep the files current

Update these in the same commit as the change:

- A feature ships or its behaviour changes: `docs/FEATURES.md` and `CHANGELOG.md` (Unreleased).
- A bug users could hit is fixed: `CHANGELOG.md`, and close its issue with `Fixes #N` in the commit message.
- A choice is made that someone might later question or undo: add an entry to `docs/DECISIONS.md`. Never rewrite old entries; add a new one that replaces them.
- A roadmap item starts, finishes or moves: `docs/ROADMAP.md`.
- A version is released: follow Releasing in the README. Unreleased in `CHANGELOG.md` becomes that version's section, and its release notes come from there.
- A bug or task is found but not handled now: open an issue with labels. Do not add it to `docs/bugs.md`.

## Build and test

```bash
brew install xcodegen
./bootstrap.sh          # fetches zsign and OpenSSL, generates Rubidium.xcodeproj
make project            # regenerate after editing project.yml or adding files
make test SIMULATOR='platform=iOS Simulator,name=iPhone 17'
```

`Rubidium.xcodeproj` is generated and not checked in. Change `project.yml` instead.

### Running in the simulator

Use a Release build. Debug builds spend seconds loading before the app starts, which makes launch look broken.

```bash
xcodebuild build -project Rubidium.xcodeproj -scheme Rubidium -configuration Release \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build/simrel
```

The simulator has no system installer for IPAs. `Tools/sim-installd/sim-installd.py` stands in for it: run it on the Mac, and it checks each signed IPA the way a phone would, then installs it in the simulator. Simulator builds also accept two launch arguments:

- `-RubidiumImportIdentity <pem> <profile>` imports a signing identity.
- `-RubidiumImportSigned <ipa>` adds an already signed IPA to Library.

The simulator cannot prove that a real over-the-air install works. Test changes to the install path on a phone too.

## Rules

- **This repository is public.** Never commit names, email addresses, device IDs, team IDs, local paths, account details in screenshots or captured screens, or any signing material. Read the diff for these before every push.
- **iOS 15 is the minimum.** Guard newer APIs with `#available` and give older versions something that works.
- **System components first.** Match the App Store by measuring it (`Tools/design-diff`), not by eye.
- **No Mach-O or code-signature code.** That stays inside zsign.
- **Keep slow work off the main thread**, above all at launch.
- **A bundle identifier does not identify an app.** Many different builds share one. Several past bugs came from forgetting this.
- **Fix broken features.** Do not remove them or leave them broken.
- **Every bug fix gets a test** when there is a place to put one.
- **Commit messages** say what changed in plain words. No attribution or co-author lines.

## Branches

`main` is always the current app. Work on a short branch, and merge it once it builds and its tests pass.
