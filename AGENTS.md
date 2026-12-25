# Repository instructions

This is a native macOS 26 menu-bar clipboard history application built as a Swift Package. It runs as one process with two production targets and no Finder extension.

## Sources of truth

- `README.md` (and synchronized English `README.en.md`) is the user-facing front page (installation, Gatekeeper unblock, optional Accessibility auto-paste, daily use, Settings, updates, non-Developer-ID limits, privacy); keep maintainer-only material out.
- `DESIGN.md` owns the adaptive Light/Dark native glass design system (tokens, typography, layout metrics, interaction behavior).
- `docs/RELEASING.md` owns release maintenance, signing key and certificate storage, Keychain timeout, recovery, and the Developer ID upgrade path.
- `CONTRIBUTING.md` owns contributor setup/checks/PR expectations; `SECURITY.md` owns vulnerability reporting; `CHANGELOG.md` owns released version history.
- `Sources/Bufer/Resources/Bufer-Info.plist` owns canonical version, Sparkle feed URL, public EdDSA key, and app metadata.
- `Sources/Bufer/Resources/{ru,en}.lproj/Localizable.strings` own user-visible strings (identical key sets and printf specifiers); `InfoPlist.strings` keep `CFBundleDisplayName` and `CFBundleName` as `Bufer` in both locales.

## Package layout

The package has two production targets plus the `BuferTests` test target:

- `BuferCore` — pure local domain library with clipboard item models, classification, privacy filtering, the atomic history store, search and date grouping, configuration, hotkey descriptors, color parsing, and the explicit-bundle localization helper. It has no AppKit, Carbon, or Sparkle dependency.
- `Bufer` — the menu-bar executable (`LSUIElement = true`) with AppKit, SwiftUI, Carbon global hotkeys, the Clipboard History & Settings `NSPanel`, system integration, and Sparkle updates. It links Sparkle with the `@executable_path/../Frameworks` rpath and excludes `Resources` from the SwiftPM target.

There is no Xcode project and no Finder Sync extension. Keep `Package.swift` settings aligned with this layout.

## Required contracts

- **No SwiftPM resources or `Bundle.module`.** Neither target declares `resources:`. Resource directories are excluded in `Package.swift` and copied explicitly by `scripts/package-app.sh`. Never call `Bundle.module`; localization always goes through `BuferLocalization.localized` with an explicit `Bundle` (`Bundle.main` in the host). Keep complete Russian and English string tables with identical key sets and printf format specifiers in both `Localizable.strings` tables, and keep `CFBundleDisplayName` and `CFBundleName` set to `Bufer` in both `InfoPlist.strings` tables and the base plist; `LocalizationParityTests` enforces this. The system language selects the locale; there is no in-app language picker.
- **Manual bundle assembly and inner-to-outer signing.** `scripts/package-app.sh` assembles `dist/Bufer.app` (thins Sparkle Mach-Os to `arm64`, strips headers/modules and local symbols, copies `Info.plist`, `Bufer.icns`, and explicit `ru.lproj`/`en.lproj` with `Localizable.strings` + `InfoPlist.strings`) and signs inner-to-outer via `BUFER_SIGN_IDENTITY` (default `-`): Sparkle XPC helpers (`Downloader.xpc`, `Installer.xpc`), `Updater.app`, and `Autoupdate` with `--options runtime` → `Sparkle.framework` → `Bufer.app`. Never pass `--deep` to `codesign --sign` (overwrites helper hardened runtime). Verify with `codesign --verify --deep --strict`. Releases are signed with the self-signed `Bufer Release` certificate pinned as `release_certificate_sha1` in `scripts/release-metadata.sh`; macOS ties each user's Accessibility grant to it, so replacing it revokes the grant for everyone. Every Mach-O must be `arm64`-only; exclude Sparkle headers/modules, SwiftPM `.bundle` dirs, and private files (`.claude`, `.agents`, `.git`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`).
- **Local private storage.** User data lives in `~/Library/Application Support/Bufer/` (or a validated `BUFER_DATA_DIR`): `config.json`, `history.json`, `blobs/`, and the instance lock. Support, `blobs/`, and lock directories use `0700` (`O_NOFOLLOW` + `fstat`); atomic writes use `openat(O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)`, `fchmod(0o600)`, and `renameat`. Reads reject symlinks, non-regular files, wrong owners, oversized payloads, and invalid blob names. Corrupt manifests/configs are preserved via symlink-safe `renameat` (`history.corrupt-*.json`, `config.corrupt-*.json`); `HistoryStore` fails closed on invalid directories, and degraded `BuferConfigStore` loads keep tracking paused, `fetchLinkPreviews = false`, and startup retention disabled until settings are saved. Images cap at 25 MB (skipped, never truncated); eviction/deletion remove orphaned blobs; retention/Clear History affect only unpinned entries; re-copying identical content updates `lastCopiedAt` and increments `timesCopied`.
- **Privacy, scoped network boundary, and zero clipboard logging.** No telemetry, analytics, or cloud sync. Network traffic is limited to optional Sparkle updates and website link previews (`og:image`, title, `favicon`) in `Sources/Bufer/System/LinkMetadataFetcher.swift`, governed by `BuferConfig.fetchLinkPreviews` (default `true`). `LinkMetadataFetcher` uses an ephemeral cookie-free `URLSession`, blocks non-HTTP(S) schemes, userinfo, `localhost`/private/link-local/reserved IPs (IPv6 Global Unicast `2000::/3` allowlist, off-pool timeout-bounded DNS, redirects, and `remoteAddress` metrics), HTTPS downgrades, and sensitive query keys (including IP literals), caps source image dimensions before thumbnail decode to bounded PNGs, and caches them in `blobs/`. OCR and QR (`Sources/Bufer/System/VisionImageExtractor.swift`) run offline via Apple Vision. Clipboard contents, URLs, extracted text, paths, and settings must never reach logs, diagnostics, error text, or the update channel. `scripts/release-checks.sh` statically rejects `LPMetadataProvider`/`AsyncImage` and `print(`/ `debugPrint(`/ `dump(`/ `NSLog(`/ `Logger(`/ `os_log(`/ `OSLog` anywhere in `Sources/`, and `URLSession` outside `LinkMetadataFetcher.swift`; never weaken these guards. `ClipboardMonitor` polls every `0.35s` and on app deactivation (`didDeactivateApplicationNotification`), seeds change count without scraping pre-existing contents, skips concealed/transient/auto-generated/password-manager pasteboard types (`PrivacyFilter`) and excluded apps (10 defaults) before reading payloads, extracts RTF plain-text fallback on `@MainActor` in `SystemPasteboardReader` (keeping `BuferCore` free of `AppKit`), respects `NSPasteboard.AccessBehavior` without prompt loops, and suppresses Bufer's own writes.
- **Clipboard actions and Accessibility fallback.** Primary action writes to `NSPasteboard.general`, closes the panel, restores the prior app, and posts synthetic `⌘V` only when Accessibility trust is granted (`AXIsProcessTrustedWithOptions` with prompt disabled — do not gate on `CGPreflightPostEventAccess()`, which caches `false` for the process lifetime after a live grant); otherwise it stays copy-only with no startup prompt. `⇧↵` strips formatting on text entries or pastes images as PNG. Keyboard handling preserves IME marked text and ignores key-repeat on action shortcuts; `Esc` closes active overlays (mutually exclusive via `HistoryOverlay`) or clears non-empty search before closing the panel, and focus loss dismisses the panel except while shortcut recording, an external modal (`NSOpenPanel`), `Clear History`, `Delete Recent`, `Rename`, `Edit Content`, `NSSavePanel`, or `NSSharingServicePicker` is open. Settings live inside the same `NSPanel` owned by `ClipboardPanelController` (no `NSPopover` and no SwiftUI `WindowGroup`).
- **Single instance and isolated data directory.** `Sources/Bufer/main.swift` claims `<support-dir>/<bundle-id>.instance.lock` via `flock` (`O_NOFOLLOW`, `0600`, `LOCK_EX | LOCK_NB`) before creating `NSApplication`, UI, or network clients. Secondary copies send a payload-free `DistributedNotificationCenter` activation signal with bounded retries, exit `0` without a status item, and never inspect or kill other processes; the primary opens the panel idempotently. `BUFER_DATA_DIR` (validated absolute, non-root, NUL-free path in `BuferConstants`) isolates all data and the lock for tests/smoke runs; `BUFER_DISABLE_UPDATER=1` skips Sparkle startup and `BUFER_DISABLE_LINK_PREVIEWS=1` disables outbound link preview fetches.
- **Calendar versioning and single-plist parity.** `CFBundleShortVersionString` and `CFBundleVersion` share calendar version `YY.M.D.N` (Moscow date + daily sequence) in `Sources/Bufer/Resources/Bufer-Info.plist`. `scripts/release-metadata.sh` enforces parity and monotonicity; `CHANGELOG.md` requires a matching `## <version> — <YYYY-MM-DD>` section. Published versions are immutable; never reuse or move a released tag or artifact.
- **Updates and Keychain timeout.** Sparkle handles updates over HTTPS (`SUFeedURL` → latest `appcast.xml`), with `SUPublicEDKey` in `Bufer-Info.plist`, `SUEnableAutomaticChecks = true`, `SUAutomaticallyUpdate = false`, `SUScheduledCheckInterval = 86400`, and the private EdDSA key in the login Keychain (`ed25519`) only. `scripts/release-metadata.sh` wraps `generate_appcast` and `sign_update` in `run_with_timeout` (`BUFER_KEYCHAIN_TIMEOUT_SECONDS`, default `20`), killing the child process group on timeout, `SIGTERM`, or `SIGINT`; keep wrappers and tests intact.

## Releases

`.claude/skills/release` is the canonical release skill; `.agents/skills/release` is a repository-relative symlink to it, so Claude Code and Codex read one source. It is a private repository skill and must never be bundled into the application or published artifacts.

Publication is a separate, explicitly authorised step. The full procedure lives in `docs/RELEASING.md`; every release must attach `appcast.xml`, and both version fields in `Bufer-Info.plist` must be bumped together.

## Public repository

This repository is public. Keep maintainer-only material out of `README.md` and `README.en.md`, and never commit local absolute paths, clipboard contents, or secrets. For consistency of the community files (`LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/`) with the owner's other public repositories, use an owner-designated reference. If none is documented, ask which repository to follow before changing policy.

## Validation

Run targeted tests while iterating (`swift test --filter <TestClass>`), then the baseline checks before finishing:

```sh
swift build
swift test
```

After changing release scripts or their regression tests:

```sh
python3 scripts/test-release-scripts.py
```

Verify calendar version, host-plist version parity and the changelog section (the release metadata script uses zsh):

```sh
zsh -c 'source scripts/release-metadata.sh; require_calendar_version; require_matching_host_version; require_strictly_increasing_version; extract_release_notes >/dev/null'
```

After changing packaging, resources, application metadata or release-facing behavior:

```sh
scripts/package-app.sh
BUFER_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh dist/Bufer.app
scripts/smoke-test-app.sh dist/Bufer.app
```

`scripts/package-app.sh` replaces ignored `dist/Bufer.app` and runs static smoke checks (`BUFER_SMOKE_STATIC_ONLY=1`: plists, resources/localizations, private-file absence, `arm64`-only binaries, Sparkle helper hardened runtime, code signature). Full smoke launches the packaged copy with temporary `BUFER_DATA_DIR` and `BUFER_DISABLE_UPDATER=1`, verifies the session lock and secondary-instance exit `0`, and refuses `/Applications/Bufer.app` or `~/Applications/Bufer.app`. Complete release gate: `scripts/release-checks.sh` (or `scripts/release-checks.sh --guards-only` for static repository guards between releases).

After app code, resource, metadata, or packaging changes in the main checkout (skip docs-only edits and isolated worktrees), package with `Bufer Release` when in Keychain, else `Bufer Local Dev` (never for releases) — a stable certificate preserves Accessibility, and `Bufer Release` also keeps it when switching between local and released builds — replace `/Applications/Bufer.app` via `ditto`, and restart:

```sh
app=/Applications/Bufer.app; pat="^$app/Contents/MacOS/Bufer$"
sign=-
for name in "Bufer Local Dev" "Bufer Release"; do
  security find-identity -p codesigning 2>/dev/null | grep -Fq "\"$name\"" && sign=$name
done
BUFER_SIGN_IDENTITY="$sign" scripts/package-app.sh
osascript -e 'if application id "dev.gotacat.Bufer" is running then tell application id "dev.gotacat.Bufer" to quit'
for _ in {1..25}; do pgrep -f "$pat" >/dev/null || break; sleep 0.2; done
! pgrep -f "$pat" >/dev/null && rm -rf "$app" && ditto dist/Bufer.app "$app" && open -a "$app"
```

There is no automated UI test suite; visually inspect affected Clipboard History and Settings panel flows for UI changes, and confirm the live panel and copy/paste fallback against a packaged copy using synthetic data only. Never attach real clipboard contents, secrets, or unredacted clipboard screenshots to issues, pull requests, logs, or reports.

<!-- x9-context-files-generator:execution:start -->
## Execution discipline

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Use the project's existing verification tools. Do not build a separate acceptance framework merely to verify a routine change.
- After a check fails, run the failing check and checks affected by its fix. Repeat a previously passing check when the change could invalidate its result or the project requires a fresh run.
- Keep code comments focused on non-obvious reasons, invariants, and workarounds. Preserve license notices and useful API documentation; avoid narrating the code.
<!-- x9-context-files-generator:execution:end -->

<!-- x9-context-files-generator:sources-of-truth:start -->
## Sources of truth and decisions

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Use the repository's existing source for each relevant fact; link to it instead of maintaining a competing copy. Follow explicit project rules when sources disagree.
- Distinguish proposals, accepted decisions, and historical evidence. Do not present an inference or an unapproved proposal as an accepted project decision.
- Read sources relevant to the current task. Do not create a work registry, decision log, or status document merely to satisfy this block.
<!-- x9-context-files-generator:sources-of-truth:end -->

<!-- x9-context-files-generator:documentation:start -->
## Documentation discipline

Shared defaults from the `x9-context-files-generator` template. Repository-specific instructions outside this block take precedence. Local contains optional pointers to existing project resources.

- Update current documentation affected by a change. Preserve historical plans and research as historical evidence rather than silently rewriting them to describe the present.
- Keep setup and verification procedures in their existing scripts or documentation, with concise entry points in README or agent instructions where useful.
- Keep current work status in its existing home; do not maintain competing status summaries across documents.
- For documentation-only changes, run the applicable documentation checks and inspect changed repository-relative links. Run code checks when the change affects what they verify.
- Use a tool's configured artifact location instead of creating a parallel directory.
<!-- x9-context-files-generator:documentation:end -->

<!-- x9-context-files-generator:compound-engineering:start -->
## Compound Engineering

Shared overrides from the `x9-context-files-generator` template. Explicit user and repository instructions take precedence. Local records existing project facts and scoped delegations; project-specific workflow rules belong outside this block.

These rules bind every Compound Engineering executor that plans or implements a delivery stage and take precedence over skill defaults. The acceptance lead is the user or an agent or role the user has explicitly authorized to accept this work. This block neither requires a CTO nor creates another project role.

- Any work, including review, planning, and implementation, may use a model from another provider configured in this environment and give it the private-repository content the work needs, without separate confirmation. Inside T3 Code, launch such a worker through T3 `delegate_task`, not through a skill's own launcher such as `ce-work` cross-model execution, so the user can see and stop it in the app.
- Multi-model work (Bake-off candidates, oracle panels, cross-model review) follows the active model-routing configuration (`~/.agents/models.md` and `~/.agents/models.json`, with repository `.x9-models.json` and `.x9-cto.json` overrides) unless the user asks otherwise.
- Unless the user explicitly authorizes a different shipping path, shipping for a delivery stage ends at local commits in the authorized checkout: do not push, open or update a pull request, merge, babysit, or write to a tracker. This is the project-defined shipping process for standalone `ce-work` and an explicit `commit only` override for interactive `ce-debug` runs within the stage. Publication after acceptance follows the user's explicit grant and repository instructions; without one, the owner publishes after acceptance.
- For any paid external action in a delivery stage, stay within the approved target, actions, attempt count, and budget; if a previous attempt's outcome is unknown, reconcile it through read-only status or receipts before considering another attempt rather than risking a duplicate paid action.
- Before planning, implementing, verifying, accepting, simplifying, reviewing, or retrying a paid action for a delivery stage with `ce-*` skills (`ce-plan`, `ce-work`, `ce-debug`, `ce-simplify-code`, `ce-code-review`), read `.agents/policies/compound-engineering.md` (and re-read it if compacted) — it owns stage Verification Contracts, depth assessment, per-unit fresh subagent commits, acceptance, simplify/review sequencing, and departures. If the file is missing or unreadable, stop only the dependent stage work and report it.
<!-- x9-context-files-generator:compound-engineering:end -->
