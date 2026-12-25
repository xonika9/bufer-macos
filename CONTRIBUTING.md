# Contributing

Thanks for looking. This is a small, deliberately narrow menu-bar clipboard
history utility: it captures clipboard entries locally, lets you recall and
paste them through one glass panel, and does nothing else. The most useful
contributions are bug reports with a reproduction, compatibility findings, and
focused fixes.

Never include real clipboard contents, passwords, secrets, personal file paths,
or unredacted clipboard screenshots in issues, pull requests, logs or test
fixtures. Use synthetic data and redact screen captures.

## Environment

- macOS 26 or newer, Apple Silicon;
- Xcode 26 with Swift 6.2 or newer.

The project is a Swift Package with no Xcode project file. Open `Package.swift`
through File → Open in Xcode, or work from the command line.

## Checks

Run these after any code change:

```sh
swift build
swift test
```

After changing release scripts or their regression tests:

```sh
python3 scripts/test-release-scripts.py
```

Verify calendar version, host-plist parity and the changelog section:

```sh
zsh -c 'source scripts/release-metadata.sh; require_calendar_version; require_matching_host_version; require_strictly_increasing_version; extract_release_notes >/dev/null'
```

After changing packaging, bundled resources, application metadata or release-facing behavior:

```sh
scripts/package-app.sh
BUFER_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh dist/Bufer.app
scripts/smoke-test-app.sh dist/Bufer.app
```

`scripts/package-app.sh` replaces the ignored `dist/Bufer.app` artifact and
already runs the static smoke checks. `BUFER_SMOKE_STATIC_ONLY=1` checks plists,
exact resource and localization lists, private-file absence, `arm64`-only
binaries, Sparkle helper hardened runtime flags, and the code signature without
launching anything. The full smoke test launches the packaged copy with an
isolated temporary `BUFER_DATA_DIR` and `BUFER_DISABLE_UPDATER=1`, verifies the
session lock and that a second copy exits `0`, and refuses to run against an
installed `/Applications/Bufer.app` copy.

There is no automated UI test suite. Inspect affected Clipboard History panel
and Settings flows visually when you change the interface, and exercise
capture, search, actions, paste/copy fallback and Settings against a packaged
copy using synthetic clipboard entries only. Clean up temporary windows and
synthetic data afterwards.

## Contracts that must not regress

These are load-bearing. A change that weakens one of them will not be merged
without a very good reason stated in the pull request.

- **Single process, two targets.** `BuferCore` holds pure local domain logic;
  `Bufer` is the `LSUIElement` menu-bar executable with AppKit/SwiftUI, Carbon
  hotkeys, the Clipboard History panel and Sparkle. There is no Xcode project
  and no Finder extension.
- **Privacy and scoped network boundary.** No telemetry, analytics, or cloud
  sync. Network traffic is restricted to optional Sparkle updates and website
  link previews (`og:image`, page title, `favicon`) inside
  `Sources/Bufer/System/LinkMetadataFetcher.swift` (ephemeral cookie-free
  `URLSession`, private-IP/DNS/redirect/SSRF and sensitive-query guards,
  toggleable in Settings). OCR and QR extraction run strictly offline via Apple
  Vision. Clipboard contents, URLs, extracted text, and file paths never reach
  logs, diagnostics, error text, or the update channel. `scripts/release-checks.sh`
  enforces static guards forbidding `LPMetadataProvider`/`AsyncImage`, any
  `URLSession` outside `LinkMetadataFetcher.swift`, and logging calls anywhere
  in `Sources/`.
- **Sensitive pasteboard filtering.** Ignore concealed, transient,
  auto-generated and legacy password-manager pasteboard types, and copies from
  excluded applications, before reading payload data. Respect macOS clipboard
  access behavior without looping system prompts.
- **Private local storage.** `config.json`, `history.json` and `blobs/` live in
  a `0700` directory with atomic `0600` files, owner and symlink validation,
  bounded image sizes, and orphan blob cleanup. Pinned entries survive retention
  and history clearing. Re-copying identical content deduplicates instead of
  creating a duplicate row.
- **Clipboard actions and auto-paste fallback.** Bufer writes its own selected
  payload to the pasteboard without re-capturing it. Plain-text paste strips
  rich text and attachments. Synthetic `⌘V` is posted only when Accessibility
  trust is granted (`AXIsProcessTrustedWithOptions` with prompt disabled; do not
  gate on `CGPreflightPostEventAccess()`); without it, the primary action
  copies, closes the panel, restores focus and shows no startup permission
  prompt.
- **Single instance and isolated data.** The advisory `flock` lock is claimed in
  `Sources/Bufer/main.swift` before UI creation. A secondary copy signals the
  primary and exits `0`; another process is never terminated. Keep the validated
  `BUFER_DATA_DIR` override working for tests, smoke runs and GUI verification.
- **Localization.** All user-visible text exists in Russian and English in both
  `Localizable.strings` tables with matching keys and format specifiers, plus
  `InfoPlist.strings` for the localized display name. Localization always goes
  through `BuferLocalization` with an explicit `Bundle.main` — never
  `Bundle.module`.
- **Version parity.** `CFBundleShortVersionString` and `CFBundleVersion` in
  `Sources/Bufer/Resources/Bufer-Info.plist` hold the same calendar version
  `YY.M.D.N`. Change both values together.
- **Updates.** Updating stays on Sparkle, the feed stays HTTPS,
  `SUPublicEDKey` stays in `Bufer-Info.plist`, and the private EdDSA key stays in
  the login Keychain only. Keep `BUFER_KEYCHAIN_TIMEOUT_SECONDS` wrappers around
  Sparkle's signing tools intact.
- **Packaging and signing.** The bundle is assembled by
  `scripts/package-app.sh`. When you add or change a bundled resource, update
  `Package.swift`, that script and the static checks in
  `scripts/smoke-test-app.sh`. Sign inner-to-outer and never pass `--deep` to
  `codesign --sign`: deep signing overwrites Sparkle helpers' hardened runtime
  flag.
- **No leaks.** The shipped bundle contains no private tooling (`.claude`,
  `.agents`, `.git`, `AGENTS.md`, `CLAUDE.md`, `SKILL.md`), Sparkle headers or
  modules, SwiftPM resource bundles or secret material.

`AGENTS.md` holds the full set; `DESIGN.md` owns the visual, interaction and
wording constraints.

## Pull requests

- Work from `main` and keep the change focused; unrelated cleanup makes review
  harder and gets asked out.
- Match the surrounding code: naming, comment density, and the existing
  idioms.
- Add or extend tests for behavior you change. The suite is fast; there is no
  excuse for skipping it.
- Describe what you verified and what you did not. An honest gap is fine; a
  claim that does not hold is not.
- Attach no real clipboard contents, secrets, personal paths or unredacted
  clipboard screenshots.
- Bufer, Kontext and Rusifikator share one design system. When you change a
  shared file or the family section of `DESIGN.md`, say so, so the siblings can
  follow.
- User-visible changes belong in the `Unreleased` section of `CHANGELOG.md`.

Releases are cut by the maintainer; see [docs/RELEASING.md](docs/RELEASING.md).

## Security

Do not report vulnerabilities, leaked credentials, private clipboard data or
anything containing personal data through a public issue or pull request. Follow
[SECURITY.md](SECURITY.md) instead.
