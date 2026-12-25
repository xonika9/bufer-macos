# Release checks

Run from the repository root:

```bash
zsh scripts/release-checks.sh
git diff --check
```

`scripts/release-checks.sh` is the whole mandatory gate. It scans tracked and untracked non-ignored text files for key, token and local home-path patterns, runs the static network-boundary and zero-clipboard-logging guard against `Sources/`, runs the release-script regression tests, builds, runs the test suite, verifies that both version fields in `Bufer-Info.plist` hold the same calendar version and that `CHANGELOG.md` has a section for it dated the same day, packages the single `Bufer.app` bundle signed with the `Bufer Release` certificate, smoke-tests the packaged bundle including the single-instance guard in an isolated `BUFER_DATA_DIR`, and finally builds and verifies the release artifacts.

The gate builds and checks local artifacts; it never publishes or uploads them. SwiftPM may need the network to fetch dependencies and binary artifacts, especially on the first build. Installing missing scanner dependencies may also require the network.

Building the update metadata and verifying signatures read the private EdDSA key from the Keychain, and macOS may put an authorisation dialog on screen and wait. `scripts/release-metadata.sh` bounds `generate_appcast` and `sign_update` with `BUFER_KEYCHAIN_TIMEOUT_SECONDS` (positive integer, default `20`), so the gate fails fast with a clear timeout message instead of hanging. Answer the dialog with «Всегда разрешать», or raise `BUFER_KEYCHAIN_TIMEOUT_SECONDS` for that run. `codesign` can raise the same dialog for the `Bufer Release` private key; it has no timeout, so a gate stalled at the package step is waiting for that answer. Until it is answered, the gate is neither passing nor failing; a timeout is a `BLOCKED` result, never a pass.

## Reading the result

The smoke test launches the packaged application with an isolated temporary `BUFER_DATA_DIR` and `BUFER_DISABLE_UPDATER=1`, then starts a second copy. It fails when a second instance stays alive, which protects the guarantee that only one menu bar icon can exist, and it checks that the session lock is claimed. Full launch mode refuses to run against an installed `/Applications/Bufer.app` or `~/Applications/Bufer.app` copy; `BUFER_SMOKE_STATIC_ONLY=1` runs only static checks and works on installed copies.

The packaged application is checked as one release: both version fields must match, `SUFeedURL` must be the canonical HTTPS feed, `SUPublicEDKey` must be a 32-byte base64 key matching the source plist, update settings must keep automatic checks on with user-confirmed installation and the 86400-second interval, every Mach-O binary must be `arm64` only, Sparkle XPC helpers must keep hardened runtime, resources must be exactly `Bufer.icns`, `ru.lproj` and `en.lproj` with matching string tables, and the bundle must contain no private tooling (`.claude`, `.agents`, `.git`, `SKILL.md`, `AGENTS.md`, `CLAUDE.md`), Sparkle headers or SwiftPM resource bundles. The packaging script signs inner-to-outer without `--deep`; never replace that with a deep sign of the outer application.

Artifact verification fails when the update feed is not HTTPS, when `appcast.xml` does not describe the released version, when the download address does not match the release tag, when the EdDSA signature is missing or does not match the disk image or `SUPublicEDKey`, when `sign_update` is unavailable or times out, when the checksums disagree, or when the artifacts carry secret material.

By default, `scripts/verify-release-artifacts.sh` checks local `dist/release`, including the release notes. For publication verification, download the published disk image, `appcast.xml` and `SHA256SUMS` into a separate temporary directory, then run `scripts/verify-release-artifacts.sh <download-directory>`. This mode checks that three-file attachment set; it does not require a separate release-notes file. It never substitutes the local build for downloaded files.

## Documentation prose

Resolve the installed `humanizer-ru` skill and its bundled scanner from the live runtime, apply the skill to the final Russian documentation at documentation-level intensity, and run the scanner against the Russian documentation changed for this release, then confirm that `README.en.md` still states the same facts. Treat findings as evidence to review, never as permission to damage a fact, command, identifier, link or supported-behaviour claim. If scanner dependencies are missing, install them only in an ephemeral environment.

## When something is unavailable

Record the exact commands and their outcomes. If an executable, dependency, credential, network route or GitHub permission is missing, mark the gate `BLOCKED` and name the missing prerequisite. Never silently skip a check.
