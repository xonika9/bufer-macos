## What changes

<!-- One or two sentences on the behavior that changes, from the user's side. -->

## Why

<!-- The problem this solves. Link an issue if there is one. -->

## How it was verified

<!-- Name what you actually ran and what it said. An honest gap is fine. -->

- [ ] `swift build`
- [ ] `swift test`
- [ ] `python3 scripts/test-release-scripts.py` (if release scripts or guards changed)
- [ ] `scripts/package-app.sh` and `scripts/smoke-test-app.sh` (if packaging, resources or metadata changed)
- [ ] Affected Clipboard History panel and Settings flows inspected visually (if the interface changed)

## Data safety

- [ ] No real clipboard contents, passwords, secrets, personal file paths or unredacted clipboard screenshots are included in this pull request, commits, logs or attachments.
- [ ] Any test or reproduction data is synthetic.

## Contracts

- [ ] No telemetry and no network traffic besides optional Sparkle updates and website link previews.
- [ ] Clipboard contents and file paths never reach logs, diagnostics, error text or the update channel.
- [ ] Privacy markers and excluded applications are still checked before reading pasteboard payloads.
- [ ] Local storage stays private (`0700` directory, atomic `0600` files) and pinned entries survive retention and history clearing.
- [ ] Auto-paste still falls back to copy-only without Accessibility permission.
- [ ] Localization still uses an explicit `Bundle.main` and Russian/English keys stay in parity, with no `Bundle.module` (if UI strings changed).
- [ ] Both version fields in `Bufer-Info.plist` carry the same calendar version (if metadata changed).
- [ ] Packaging still signs inner-to-outer without `--deep` and ships no private tooling (if packaging or resources changed).
- [ ] Visuals and wording follow `DESIGN.md`; shared family files stay identical across the sibling repositories (if the interface changed).
- [ ] User-visible changes are recorded in the `Unreleased` section of `CHANGELOG.md`.
