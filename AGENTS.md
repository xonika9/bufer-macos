# Repository instructions

This is a native macOS 26 menu-bar clipboard history application built as a Swift Package. It runs as one process with two production targets and no Finder extension.

## Sources of truth

- `README.md` is the public front page: what Bufer adds to clipboard history, installation including the first-launch Gatekeeper unblock and the optional Accessibility permission for auto-paste, daily use, Settings, updating, the limits of a build without Developer ID, and privacy. It is written for the person who installs the application, not for the maintainer. `README.en.md` is its English translation and must stay in step with it.
- `DESIGN.md` owns the adaptive Light/Dark native glass design system: color tokens, typography, layout metrics, and interaction behavior for the Clipboard History panel and Settings popover.
- `docs/RELEASING.md` owns release maintenance: version numbering, the release scripts, isolated data directories, the Keychain timeout, storage of the update signing key, preparing the next version, recovery from a failed release, and the Developer ID upgrade path.
- `CONTRIBUTING.md` owns the contributor-facing environment, checks and pull request expectations; `SECURITY.md` owns vulnerability reporting and scope.
- `CHANGELOG.md` owns the user-visible history of released versions.
- `Sources/Bufer/Resources/Bufer-Info.plist` owns the canonical version, the update feed address, the update signing public key, and the application metadata.
- `Sources/Bufer/Resources/{ru,en}.lproj/Localizable.strings` own the user-visible strings of the application; `Sources/Bufer/Resources/{ru,en}.lproj/InfoPlist.strings` keep `CFBundleDisplayName` and `CFBundleName` as `Bufer` in both locales. Both tables must keep identical key sets in Russian and English.

## Package layout

The package has two production targets plus the `BuferTests` test target:

- `BuferCore` — pure local domain library with clipboard item models, classification, privacy filtering, the atomic history store, search and date grouping, configuration, hotkey descriptors, color parsing, and the explicit-bundle localization helper. It has no AppKit, Carbon, or Sparkle dependency.
- `Bufer` — the menu-bar executable (`LSUIElement = true`) with AppKit, SwiftUI, Carbon global hotkeys, the Clipboard History `NSPanel`, the Settings `NSPopover`, system integration, and Sparkle updates. It links Sparkle with the `@executable_path/../Frameworks` rpath and excludes `Resources` from the SwiftPM target.

There is no Xcode project and no Finder Sync extension. Keep `Package.swift` settings aligned with this layout.

## Required contracts

- **No SwiftPM resources or `Bundle.module`.** Neither target declares `resources:`. Resource directories are excluded in `Package.swift` and copied explicitly by `scripts/package-app.sh`. Never call `Bundle.module`; localization always goes through `BuferLocalization.localized` with an explicit `Bundle` (`Bundle.main` in the host). Keep complete Russian and English string tables with identical key sets and printf format specifiers in both `Localizable.strings` tables, and keep `CFBundleDisplayName` and `CFBundleName` set to `Bufer` in both `InfoPlist.strings` tables and the base plist; `LocalizationParityTests` enforces this. The system language selects the locale; there is no in-app language picker.
- **Manual bundle assembly and inner-to-outer signing.** `scripts/package-app.sh` builds release binaries, validates the Sparkle framework tree, copies it with `ditto`, thins every Sparkle Mach-O to `arm64` only, removes Sparkle headers and modules, strips local symbols from the executable, copies `Info.plist`, `Bufer.icns`, and explicit `ru.lproj`/`en.lproj` directories containing exactly `Localizable.strings` and `InfoPlist.strings`, and signs inner-to-outer: Sparkle XPC helpers (`Downloader.xpc`, `Installer.xpc`), `Updater.app`, and `Autoupdate` with `--options runtime` → `Sparkle.framework` → `Bufer.app`. Never pass `--deep` to `codesign --sign`: a deep sign of the outer app would re-sign Sparkle's helpers and overwrite their hardened runtime flag. Verify with `codesign --verify --deep --strict`. Every Mach-O binary must be `arm64` only, the bundle must contain no Sparkle headers, modules, or SwiftPM `.bundle` directories, and it must contain no private files (`.claude`, `.agents`, `.git`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`).
- **Local private storage.** User data lives in `~/Library/Application Support/Bufer/` unless a validated `BUFER_DATA_DIR` override is set: `config.json`, `history.json`, and image/rich-text payloads under `blobs/`, plus the single-instance lock file. The support directory, `blobs/` directory, and lock directory are created or opened as real owner-owned directories with `0700` permissions using `O_NOFOLLOW` + `fstat`; the atomic writer creates temp files inside the directory with `openat(O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)`, applies `fchmod(0o600)`, and replaces by `renameat`. Reads reject symlinks, non-regular files, wrong owners, oversized payloads, and invalid blob names. Image payloads are limited to 25 MB per image; larger images are skipped rather than truncated, and deleting or evicting entries removes orphaned blobs. Retention limits apply only to unpinned entries; pinned entries are immune to retention, eviction, and ordinary history clearing. Re-copying identical content updates `lastCopiedAt` and increments `timesCopied` instead of creating a duplicate.
- **Privacy and zero network, zero clipboard logging.** There is no telemetry and no network traffic besides optional Sparkle update checks. Link previews are built strictly locally from parsed URL components and system symbols (never `LPMetadataProvider`, favicon fetches, `URLSession`, or `AsyncImage`). Clipboard contents, file paths, file names, configuration, and settings must never reach logs, diagnostics, error text, or the update channel. `scripts/release-checks.sh` enforces static guards: it rejects `LPMetadataProvider`, `URLSession`, or `AsyncImage` anywhere in `Sources/`, and rejects `print(`, `debugPrint(`, `NSLog(`, `Logger(`, or `os_log(` in `Sources/Bufer/System/ClipboardMonitor.swift`, `Sources/Bufer/System/PasteDispatcher.swift`, and `Sources/BuferCore/HistoryStore.swift`. Never weaken these guards to make a check pass. `ClipboardMonitor` polls the general pasteboard every `0.35s` after startup, seeds the change count on start and resume so pre-existing clipboard contents are never scraped, skips blocked pasteboard types (`org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`, `com.agilebits.onepassword`, `de.petermaurer.TransientPasteboardType`, `com.typeit4me.clipping`, `Pasteboard generator type`) and excluded applications before reading payload data, respects `NSPasteboard.AccessBehavior` without looping system prompts, and suppresses the change counts of Bufer's own pasteboard writes so it never re-captures them. The excluded-app list starts with Apple Passwords, Keychain Access, 1Password, 1Password 7, Bitwarden, KeePassXC, Proton Pass, Enpass, Dashlane, and LastPass.
- **Clipboard actions and Accessibility fallback.** The primary action writes the selected payload to `NSPasteboard.general`, closes the panel, restores the previously active application, and posts a synthetic `⌘V` only when both Accessibility trust and post-event access are granted. Without that permission, the primary action stays copy-only: it writes the payload, closes the panel, restores focus, and shows no permission prompt on startup or launch. `⇧↵` / Paste Without Formatting strips rich text and attachments to plain text. Keyboard handling preserves IME marked text, and the panel closes on `Esc` (clearing a non-empty search first) or focus loss except while the Clear History confirmation is open. The Settings popover stays in an `NSPopover` managed by `AppDelegate` (no SwiftUI `WindowGroup` that could intercept reopen events).
- **Single instance and isolated data directory.** Claim the session with a whole-file advisory `flock` lock keyed by the bundle identifier at `<support-directory>/<bundle-id>.instance.lock` (`O_NOFOLLOW`, `0600`, `LOCK_EX | LOCK_NB`), taken in `Sources/Bufer/main.swift` before `NSApplication`, the delegate, UI, or network clients exist. A secondary instance posts a payload-free `DistributedNotificationCenter` activation request with bounded retries, exits `0` without creating a status item, and never identifies instances by process name or terminates another process; the primary shows Settings idempotently. `BUFER_DATA_DIR`, when set to an absolute, non-root, NUL-free path, overrides the support directory for configuration, history, blobs, and the instance lock so smoke tests and GUI verification never touch real user data; keep its validation in `BuferConstants` intact. `BUFER_DISABLE_UPDATER=1` skips Sparkle startup for isolated tests and smoke runs.
- **Calendar versioning and single-plist parity.** `CFBundleShortVersionString` and `CFBundleVersion` hold the same calendar version `YY.M.D.N` in `Sources/Bufer/Resources/Bufer-Info.plist` (the release date in `Europe/Moscow`, then the release number for that day). `scripts/release-metadata.sh` enforces this with `require_calendar_version`, `require_matching_host_version`, and `require_strictly_increasing_version`; `CHANGELOG.md` needs a non-empty `## <version> — <YYYY-MM-DD>` section dated with the version's Moscow date. A published version is immutable: never reuse, move, or overwrite a released tag, release, or artifact; correct it with a new version.
- **Updates and Keychain timeout.** Updating stays on Sparkle. `SUFeedURL` is HTTPS and resolves to the `appcast.xml` of the latest release; `SUPublicEDKey` stays in `Bufer-Info.plist`; the private EdDSA key stays in the login Keychain (`ed25519` item) only — never in the repository, artifacts, logs, or shipped app. Keep `SUEnableAutomaticChecks = true`, `SUAutomaticallyUpdate = false`, and `SUScheduledCheckInterval = 86400`. `scripts/release-metadata.sh` wraps Sparkle's `generate_appcast` and `sign_update` in `run_with_timeout`, controlled by `BUFER_KEYCHAIN_TIMEOUT_SECONDS` (positive integer, default `20`), which kills the whole process group so a headless Keychain approval prompt fails fast with a clear message instead of hanging; keep the timeout wrappers and their tests intact.

## Releases

`.claude/skills/release` is the canonical release skill; `.agents/skills/release` is a repository-relative symlink to it, so Claude Code and Codex read one source. It is a private repository skill and must never be bundled into the application or published artifacts.

Publication is a separate, explicitly authorised step. The full procedure lives in `docs/RELEASING.md`; every release must attach `appcast.xml`, and both version fields in `Bufer-Info.plist` must be bumped together.

## Public repository

This repository is public. Keep maintainer-only material out of `README.md` and `README.en.md`, and never commit local absolute paths, clipboard contents, or secrets. For consistency of the community files (`LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/`) with the owner's other public repositories, use an owner-designated reference. If none is documented, ask which repository to follow before changing policy.

## Validation

Run the baseline checks after code changes:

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

The packaging script replaces the ignored `dist/Bufer.app` artifact and already runs the static smoke checks. `BUFER_SMOKE_STATIC_ONLY=1` checks plists, exact resource and localization lists, private-file absence, `arm64`-only binaries, Sparkle helper hardened runtime flags, and the code signature without launching anything. The full smoke test launches the packaged copy with an isolated temporary `BUFER_DATA_DIR` and `BUFER_DISABLE_UPDATER=1`, verifies the session lock and that a second copy exits `0` without disturbing the primary, and refuses to run against an installed `/Applications/Bufer.app` or `~/Applications/Bufer.app` copy. The complete release gate is `scripts/release-checks.sh`.

There is no automated UI test suite; visually inspect affected Clipboard History panel and Settings popover flows for UI changes, and confirm the live panel and copy/paste fallback against a packaged copy using synthetic data only. Never attach real clipboard contents, secrets, or unredacted clipboard screenshots to issues, pull requests, logs, or reports.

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
- Multi-model work (Bake-off candidates, oracle panels, cross-model review) uses only Claude and GPT families unless the user asks otherwise.
- Unless the user explicitly authorizes a different shipping path, shipping for a delivery stage ends at local commits in the authorized checkout: do not push, open or update a pull request, merge, babysit, or write to a tracker. This is the project-defined shipping process for standalone `ce-work` and an explicit `commit only` override for interactive `ce-debug` runs within the stage. Publication after acceptance follows the user's explicit grant and repository instructions; without one, the owner publishes after acceptance.
- For any paid external action in a delivery stage, stay within the approved target, actions, attempt count, and budget; if a previous attempt's outcome is unknown, reconcile it through read-only status or receipts before considering another attempt rather than risking a duplicate paid action.
- Before planning, implementing, verifying, accepting, simplifying, reviewing, or retrying a paid action for a delivery stage with `ce-*` skills (`ce-plan`, `ce-work`, `ce-debug`, `ce-simplify-code`, `ce-code-review`), read `.agents/policies/compound-engineering.md` (and re-read it if compacted) — it owns stage Verification Contracts, depth assessment, per-unit fresh subagent commits, acceptance, simplify/review sequencing, and departures. If the file is missing or unreadable, stop only the dependent stage work and report it.
<!-- x9-context-files-generator:compound-engineering:end -->
