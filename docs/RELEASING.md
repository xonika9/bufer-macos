# Releasing

This document is for the maintainer. It covers how a version is cut, how the
update channel is kept working, where the signing key lives, how isolated data
directories and the Keychain timeout work, how to recover from a release that
went wrong, and what changes when a Developer ID appears.

## Version numbers

Releases use calendar versions `YY.M.D.N`, for example `26.12.19.1`: the release
date in UTC without leading zeros in month and day, then the number
of the release that day, starting at 1. The number says nothing about
compatibility; incompatible changes are described in the changelog.

Bufer is a single process and ships in one bundle, so only one plist carries the
version. Both fields hold the same value:

- `CFBundleShortVersionString` and `CFBundleVersion` in
  `Sources/Bufer/Resources/Bufer-Info.plist`.

The version must strictly increase from release to release: a version that does
not increase is invisible to installed copies. After fetching the public tags
(`git fetch --tags`), `scripts/next-version.sh` prints the next one and refuses
to emit a version that does not strictly exceed every existing local `vYY.M.D.N`
release tag. `scripts/release-metadata.sh` rejects a non-calendar version, any
disagreement between the two host fields, and a missing, empty or misdated
`CHANGELOG.md` section; `scripts/release-checks.sh` and
`scripts/build-release-artifacts.sh` also verify before building that the
`v<version>` tag does not already exist and strictly exceeds the highest local
calendar tag. Because this check inspects local git tags, run `git fetch --tags`
before preparing a release so local tags are up to date.

## Scripts

These scripts build and check local artifacts; none publishes or uploads them.
SwiftPM may need the network to fetch dependencies and binary artifacts,
especially on the first build.

```sh
scripts/release-checks.sh            # the whole mandatory gate
scripts/build-release-artifacts.sh   # dmg, appcast.xml, checksums, notes
scripts/verify-release-artifacts.sh  # verify what was built
scripts/next-version.sh              # the next calendar version
```

`scripts/release-checks.sh` scans tracked and untracked non-ignored text files
for key, token and local home-path patterns, runs the static network-boundary and
zero-clipboard-logging guard against `Sources/`, runs the release-script
regression tests, checks the calendar version, host-plist version parity, strict
monotonic increase against local git tags and the dated `CHANGELOG.md` section,
then builds, runs the test suite, packages the single `Bufer.app` bundle,
smoke-tests the bundle including the single-instance guard, and finally builds
and verifies the release artifacts.

`scripts/package-app.sh` builds release binaries, validates the Sparkle
framework tree, assembles `dist/Bufer.app` with `Sparkle.framework` in a
temporary directory before swapping it atomically into place, thins every
Sparkle Mach-O to `arm64`, removes Sparkle headers and modules, strips local
symbols from the executable, copies `Info.plist`, `Bufer.icns` and explicit
`ru.lproj`/`en.lproj` string tables, and signs the bundle inner-to-outer via
`BUFER_SIGN_IDENTITY` (default `-`, ad-hoc) without `--deep`: Sparkle helpers
(preserving `--options runtime` on `XPCServices/*.xpc`, `Updater.app` and
`Autoupdate`) and the framework first, then the host app (automatically adding
`--timestamp --options runtime` to all targets when `BUFER_SIGN_IDENTITY` is a
non-ad-hoc Developer ID identity). Deep-signing the host would re-sign
Sparkle's helpers and overwrite their hardened runtime flag. The script
finishes with `codesign --verify --deep --strict` and the static bundle
checks.

`scripts/smoke-test-app.sh` runs the static checks by default and then launches
the packaged copy. It verifies that the bundle carries exactly the expected
resources (`Bufer.icns`, `ru.lproj`, `en.lproj`) and localization table pairs,
contains no private tooling or Sparkle headers, has `arm64`-only Mach-O binaries,
keeps hardened runtime on Sparkle's XPC helpers, and satisfies the update plist
constraints. In live mode it starts the app with an isolated temporary
`BUFER_DATA_DIR`, `BUFER_DISABLE_UPDATER=1` and `BUFER_DISABLE_LINK_PREVIEWS=1`,
polls until the session lock is claimed, launches a second copy and requires it
to exit with status `0` without disturbing the primary. Full launch mode refuses to run against an installed
`/Applications/Bufer.app` or `~/Applications/Bufer.app` copy, so cleanup cannot
touch an installed copy; `BUFER_SMOKE_STATIC_ONLY=1` stops after the static
checks without launching anything and still works on installed copies:

```sh
BUFER_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh dist/Bufer.app
```

The live smoke test never reads the user's real history: its temporary
`BUFER_DATA_DIR` holds `config.json`, `history.json`, `blobs/` and the session
lock. `BUFER_SMOKE_DATA_DIR` can supply a pre-created isolated directory for
lock and failure scenarios. `BUFER_DISABLE_UPDATER=1` skips Sparkle startup and
`BUFER_DISABLE_LINK_PREVIEWS=1` disables outbound link preview fetches; both are
useful for isolated smoke and development runs.

`BUFER_DATA_DIR` is the validated runtime override for the support directory:
when set to an absolute, non-root, NUL-free path it scopes configuration,
history, blobs and the instance lock under that directory instead of
`~/Library/Application Support/Bufer/`. Use it for GUI verification and
development copies so real clipboard history is never read or written:

```sh
BUFER_DATA_DIR="$(mktemp -d)" BUFER_DISABLE_UPDATER=1 dist/Bufer.app/Contents/MacOS/Bufer
```

`scripts/build-release-artifacts.sh` builds and verifies all four artifacts
(`Bufer-<version>.dmg`, `appcast.xml`, `SHA256SUMS`, `RELEASE_NOTES.md`) in a
sibling temporary staging directory before swapping them into `dist/release`, so
a failure at any stage leaves the last verified `dist/release` intact.
`scripts/make-dmg.sh` checks required tools, host version parity in
`dist/Bufer.app`, and `BUFER_SMOKE_STATIC_ONLY=1` static bundle integrity before
creating a disk image.

Regression tests for the release guards run without building the application,
accessing the Keychain or publishing anything:

```sh
python3 scripts/test-release-scripts.py
```

### The Keychain timeout

Building the update metadata and verifying signatures reads the private EdDSA
key from the login Keychain through Sparkle's `generate_appcast` and
`sign_update`, and macOS may put an authorization dialog on screen and wait. An
unattended gate would otherwise look like it hangs with no output.

`scripts/release-metadata.sh` wraps those tools in `run_with_timeout`, controlled
by `BUFER_KEYCHAIN_TIMEOUT_SECONDS` (a positive integer, default `20`). When the
timeout expires the whole process group is terminated and the command ends with
a non-zero status and a message that macOS Keychain may be waiting for
interactive approval; a headless run therefore fails cleanly instead of hanging.
To let a real release pass, answer the Keychain dialog once with «Всегда
разрешать», or raise the timeout for that run:

```sh
BUFER_KEYCHAIN_TIMEOUT_SECONDS=120 scripts/release-checks.sh
```

A timeout exit is a blocker, not a passing check. Never treat it as a success or
silently skip the signing step.

## Cutting a version

1. Record the changes in the `Unreleased` section of `CHANGELOG.md`.
2. Fetch the public tags (`git fetch --tags`) and take the version from
   `scripts/next-version.sh`.
3. Set it in both `CFBundleShortVersionString` and `CFBundleVersion` of
   `Sources/Bufer/Resources/Bufer-Info.plist`: both values must hold the same
   version.
4. Move the `Unreleased` content into a dated section
   `## <version> — <YYYY-MM-DD>` with the same date as the version, and leave
   an empty `Unreleased` template with `Главное`, `Установка и обновление`,
   `Совместимость` and `Несовместимые изменения`.
5. Run `scripts/release-checks.sh`.
6. Create a draft release tagged `v<version>` at the release commit.
   Attach `Bufer-<version>.dmg`, `appcast.xml` and `SHA256SUMS`. Verify that all
   three uploads completed before publishing the draft. A failed upload leaves
   the release in draft state and the previous feed in service.
7. Download those three published attachments into a separate temporary
   directory, then run `scripts/verify-release-artifacts.sh <download-directory>`.
   The default invocation checks local `dist/release`, which cannot prove that
   the published files are correct. A downloaded set does not need
   `RELEASE_NOTES.md`; local preparation still requires it. The published
   signature is first checked directly against `SUPublicEDKey`, which needs no
   local signing key; Sparkle's Keychain-backed `sign_update` then cross-checks
   it, and a missing `sign_update` or a Keychain timeout still blocks
   verification instead of skipping the check.

`appcast.xml` must be attached to **every** release. The feed address resolves
to the newest release, so a release published without it breaks updating for
every installed copy.

The repository-local `release` skill (`.claude/skills/release`, mirrored for
Codex through `.agents/skills/release`) drives this whole cycle. It is private
tooling and never ships inside the application.

## The update signing key

The private EdDSA key lives in the current user's login Keychain, in an entry
named `ed25519` created by Sparkle's `generate_keys`. The application keeps
using the same key pair across releases. It must never appear in the
repository, the artifacts, the logs or the shipped application. Only the public
half ships, as `SUPublicEDKey` in
`Sources/Bufer/Resources/Bufer-Info.plist`.

Back it up by copying the `ed25519` Keychain item to a backup Keychain kept
outside the repository; never export it to a file. The public half can be
printed at any time:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys -p
```

Losing the private EdDSA key cannot be repaired through an update: it would take a
new version carrying a new `SUPublicEDKey`, installed by hand by everyone.

## The release certificate

Releases are code-signed with the self-signed certificate `Bufer Release`, kept
with its private key in the login Keychain. `scripts/release-checks.sh` packages
with it, and `scripts/make-dmg.sh` refuses an application signed with anything
else. Its SHA-1 is pinned as `release_certificate_sha1` in
`scripts/release-metadata.sh`.

macOS ties the Accessibility grant to this certificate, so the grant survives
updates. An ad-hoc signature changes with every build and loses it. The
certificate does not satisfy Gatekeeper: the first launch still has to be
unblocked by hand. It needs no trust settings: `security find-identity` reports
it as `CSSMERR_TP_NOT_TRUSTED`, and signing and verification still work.

The first signing after import opens a Keychain dialog for `codesign`; answer it
with the login password and «Всегда разрешать».

Back the certificate up together with its private key: in Keychain Access,
export `Bufer Release` as a password-protected `.p12` and keep it outside the
repository. If it is lost, create a new one, update the pinned SHA-1 and say in
the release notes that Accessibility has to be granted again. Updates themselves
keep working, because Sparkle accepts a changed certificate while the EdDSA key
stays the same. Never change both in one release.

## Checking metadata on its own

The version and changelog helpers can be exercised without building anything.
The script uses zsh features, so source it from zsh:

```sh
zsh -c 'source scripts/release-metadata.sh; require_calendar_version; require_matching_host_version; require_strictly_increasing_version; extract_release_notes >/dev/null'
```

A pass means the calendar version is valid, both version fields in
`Bufer-Info.plist` agree, the version strictly exceeds every local calendar tag
and has no existing tag, and `CHANGELOG.md` contains exactly one non-empty
section for that version dated the same day.

## When a release fails

A published version is immutable. Tags, releases and artifacts are never reused,
moved or overwritten; a mistake is corrected by the next version.

- **Artifacts broke, nothing is published yet.** Delete `dist/release`, fix the
  cause, run `scripts/release-checks.sh` again.
- **The Keychain prompt timed out or signing is blocked.** This is a blocker for
  the gate. Answer the dialog or increase `BUFER_KEYCHAIN_TIMEOUT_SECONDS`, then
  rerun the failed check; do not bypass `generate_appcast` or `sign_update`.
- **Published, and the application is unusable.** Ship the next patch version
  the normal way. Its `appcast.xml` becomes current immediately, because the
  feed always points at the newest release.
- **Published without `appcast.xml`.** Updating is broken for every installed
  copy. Ship the next version the normal way with `appcast.xml` attached; never
  amend the already-published release.
- **The EdDSA signing key is lost.** See above: a new version with a new public key,
  installed manually.
- **A second launch leaves a second menu-bar icon or a stale lock.** Check that
  the instance lock path matches the bundle identifier and `BUFER_DATA_DIR` is
  not different between the copies meant to share a session; the kernel drops
  the advisory `flock` when the owning process exits, so never identify
  instances by process name.

## If a Developer ID appears

Four points, none of which breaks installed copies:

1. pass a "Developer ID Application" certificate (by common name or 40-character
   SHA-1) via `BUFER_SIGN_IDENTITY` (`scripts/package-app.sh` detects Developer ID
   identities directly or via `security find-identity -v -p codesigning` and
   applies `--options runtime` and `--timestamp` to the helpers, framework and
   host app automatically while signing inner-to-outer without `--deep`; ad-hoc
   and self-signed identities keep `--timestamp=none`, with `--options runtime`
   on Sparkle's helpers only);
2. add notarization (`notarytool`) and `stapler` for the finished `.dmg` to the
   release process;
3. replace the pinned `Bufer Release` requirement in
   `scripts/release-metadata.sh` and note in the changelog that Accessibility
   has to be granted once more;
4. leave the EdDSA signature alone — Sparkle checks both, and the key and the
   certificate must not change at the same time.

After that the manual unblocking steps can be dropped from the README. The
Keychain timeout and `BUFER_KEYCHAIN_TIMEOUT_SECONDS` still apply to Sparkle's
update metadata tools.
