# Development

## Requirements

- macOS Tahoe 26.2 or later
- Xcode 26.2+
- Apple Silicon (`arm64`) build host. The vendored `RNPBridge.xcframework` ships only an `arm64` macOS slice, so Intel `x86_64` builds are not supported and Intel Macs cannot build or run MacPGP.
- Bash 4+ for shell test harnesses such as `scripts/test-manual-testing-guide-modules.sh`; supported dev shells should resolve `/usr/bin/env bash` to Bash 4+.

### Architecture support matrix

The Apple Silicon requirement applies at every layer. These are distinct requirements that happen to share the same answer today:

| Layer | Requirement |
| --- | --- |
| Runtime (users) | Apple Silicon Mac (`arm64`). Intel Macs are not supported. |
| Development host | Apple Silicon Mac (`arm64`). Intel Macs cannot build the project. |
| Release/archive architecture | `arm64`-only. The release app and `RNPBridge.xcframework` contain no `x86_64` slice. |

`scripts/check-bridge-architectures.sh` reports the architectures vendored in `RNPBridge.xcframework` (and, when an app bundle is provided, the final archive's executable) and fails if they diverge from the documented `arm64`-only matrix.

> Universal (`arm64` + `x86_64`) or Intel support is **not** a current goal. Adding it would require rebuilding `RNPBridge.xcframework` with an `x86_64` macOS slice, re-validating librnp on Intel, and updating this matrix together with `scripts/check-bridge-architectures.sh`. Track it as a separate roadmap item if it is ever pursued.

## Local Setup

1. Clone the repository:
   ```bash
   git clone https://github.com/ThalesMMS/MacPGP-app.git
   cd MacPGP-app
   ```

2. Open the Xcode project:
   ```bash
   open MacPGP/MacPGP.xcodeproj
   ```

3. Build and run:
   - In Xcode: press `⌘R`.
   - From the command line: `scripts/build.sh run` builds and launches the app.
     Use `scripts/build.sh` to just build, `scripts/build.sh test` for the unit
     tests, and `scripts/build.sh --help` for all commands. By default it builds
     unsigned (no team or provisioning profile required); add `--signed` when you
     need entitlements (App Groups / keychain) to exercise the bundled
     extensions.

4. Install local quality gates:
   ```bash
   brew install swiftlint swiftformat
   scripts/install-git-hooks.sh
   ```

   The installed `pre-push` hook runs SwiftLint, SwiftFormat lint mode, the
   source guardrail scripts under `scripts/check-*.sh`, and the unit tests
   (`scripts/build.sh test`). It is the enforced gate, because GitHub Actions
   does not currently start jobs for this repository. Set
   `MACPGP_PRE_PUSH_RUN_TESTS=0` to skip the unit tests for a push. For
   maintenance-only pushes where the style tools are temporarily unavailable,
   `MACPGP_PRE_PUSH_SKIP_SWIFT_TOOLS=1` skips only SwiftLint/SwiftFormat and still
   runs the guardrails.

   The CI workflow (`.github/workflows/ci.yml`) runs the same hook plus the
   guardrail self-tests (`scripts/test-*.sh`). It is manual-only
   (`workflow_dispatch`) until Actions can run jobs here; then restore its
   `pull_request` and `push` triggers.

## Fuzzing

The parsers that read untrusted input (signature packets and armor, keyserver
responses, backup envelopes) have libFuzzer targets under `Fuzz/`. They need a
swift.org toolchain: `TOOLCHAINS=swift scripts/fuzz.sh`. See
[Fuzz/README.md](Fuzz/README.md).

## Dependencies

- Local `RNPKit` Swift wrapper backed by the vendored `Vendor/RNPBridge/RNPBridge.xcframework`
- `scripts/build.sh`, the Xcode project, and `Vendor/RNPKit/Package.swift` intentionally target macOS 26.2. The vendored bridge archive currently reports `minos 26.0`, which is compatible with that deployment target; `Vendor/RNPBridge/scripts/check-rnp-bridge-minos.sh` guards against accidentally vendoring a newer bridge.
- When running `MacPGPUITests` locally, keep the Dock from covering sheet confirmation buttons so synthesized clicks are not stolen.

### Vendored OpenPGP bridge maintenance

`Vendor/RNPBridge/VERSION.json` records the checked-in bridge snapshot. The
current bridge vendors RNP `0.18.1`, the copied RNP header reports Botan backend
`3.11.0`, the static archive contains Botan `3.11.1`, and the archive contains
json-c `0.18`. Keep this metadata synchronized with
`THIRD_PARTY_NOTICES.md`.

At the start of each calendar quarter, and before every release candidate,
check:

- RNP releases and security advisories: <https://github.com/rnpgp/rnp/releases>
  and <https://www.rnpgp.org/blog/>
- Botan security advisories and release notes:
  <https://botan.randombit.net/security.html> and
  <https://botan.randombit.net/news.html>
- Homebrew formula versions for the exact packages used by the bridge:
  `brew info rnp botan json-c`

When a security fix or intentional version bump applies, update Homebrew, then
rebuild the vendored bridge from the repository root:

```bash
HOMEBREW_PREFIX="$(brew --prefix)" Vendor/RNPBridge/scripts/build-rnp-bridge.sh
```

After rebuilding, verify and update the recorded metadata:

```bash
scripts/check-rnp-bridge-security-metadata.sh
Vendor/RNPBridge/scripts/check-rnp-bridge-minos.sh
scripts/check-bridge-architectures.sh
```

If any component version changes, update `Vendor/RNPBridge/VERSION.json`,
`THIRD_PARTY_NOTICES.md`, and release/security notes in the same change.

## Project Structure

```text
MacPGP/
├── Core/
│   ├── Models/
│   ├── Services/
│   ├── Security/
│   └── Persistence/
├── Features/
│   ├── Keyring/
│   ├── KeyDetails/
│   ├── KeyGeneration/
│   ├── Encryption/
│   ├── Signing/
│   └── Settings/
├── Navigation/
└── Shared/
    ├── Components/
    └── Extensions/
```

## Signing and entitlements

The shipped targets are the Main App plus four extensions: FinderSyncExtension,
QuickLookExtension, ThumbnailExtension, and ShareExtension. Each target's
minimum entitlement set and rationale are recorded in `MacPGP/ENTITLEMENTS.md`,
with the machine-readable source of truth in `scripts/entitlements-manifest.json`.

- `scripts/check-archive-entitlements.sh --source` validates the checked-in
  `.entitlements` files against the manifest. The local `pre-push` hook runs it
  so source drift (e.g. an unexpected App Group on the sandbox-only
  ThumbnailExtension) is caught without a signed archive.
- `scripts/check-archive-entitlements.sh --archive <path>` validates a signed
  `.xcarchive` before App Store submission (App Group, user-selected file access,
  the app's keychain access group, absence of `get-task-allow`, and the embedded
  extension inventory). See `docs/SIGNING_REFERENCE.md` and `RELEASING.md`.
