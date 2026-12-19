---
title: Bufer macOS Clipboard History - Plan
type: feat
date: 2026-12-19
topic: bufer-clipboard-history
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-brainstorm
execution: code
---

# Bufer macOS Clipboard History - Plan

## Goal Capsule

- **Objective:** Users on macOS 26+ Apple Silicon can recall, filter, inspect, pin, copy, and paste their recent clipboard items through a private, zero-telemetry native menu-bar app (`Bufer`) instead of relying on Raycast's Clipboard History plugin.
- **Product Authority:** This Product Contract owns v1 user-facing behavior, scope boundaries, and privacy invariants. Repository structure, packaging, localization, versioning, Sparkle updates, and release-script conventions inherit from the sibling `kontext-macos` and `rusifikator-macos` repositories.
- **Open Blockers:** None.

---

## Product Contract

### Summary

`Bufer` (`dev.gotacat.Bufer`, localized display name `Буфер` / `Bufer`) is a single-process macOS 26+ menu-bar clipboard history manager built with SwiftPM and no Xcode project. Pressing the configurable global shortcut (`Option + V` by default) opens a centered floating native glass panel modeled after Raycast Clipboard History with live search, type filtering, full previews, an `Information` metadata pane, and a `⌘K` actions menu. Clicking the menu-bar icon opens a Settings popover with tracking pause, shortcut configuration, Accessibility status, storage limits, app exclusions, appearance mode, launch at login, and Sparkle updates.

### Problem Frame

Using Raycast solely for Clipboard History couples an everyday system utility to a large launcher with extra footprint and external features. A dedicated native macOS app in the menu bar delivers the same fast keyboard-first recall loop, visual clarity, and rich entry previews while keeping clipboard contents strictly local with zero telemetry or network traffic outside optional Sparkle update checks.

### Key Decisions

- **Identity and localization naming** — Use app/target name `Bufer`, bundle ID `dev.gotacat.Bufer`, repository name `bufer-macos`, and localized display name `Буфер` (`ru`) / `Bufer` (`en`). Governs R1, R17. (session-settled: user-directed — chosen over Klip, Clipstack, and Klipboard: aligns with the sibling `Rusifikator` naming line)
- **Full five-type v1 coverage** — Support plain/rich text, links, images, files, and colors (`hex`/`rgb`/`hsl`) in capture, filtering, and previews from v1. Governs R3, R4, R7. (session-settled: user-approved — chosen over 4-type without colors or 3-type minimal v1: matches Raycast Clipboard History parity)
- **Complete Raycast-style action set** — Include paste, paste without formatting, copy without pasting, pin/unpin with a top `Pinned` section, open link / reveal file, delete entry, and clear unpinned history with confirmation. Governs R8, R9, R10. (session-settled: user-approved — chosen over compact action sets without pinning: pinning and plain-text paste are core daily flows)
- **Silent fallback without Accessibility** — Auto-paste via synthetic `⌘V` when Accessibility is granted; without Accessibility, `↵` copies to the clipboard and closes the panel cleanly without nagging dialogs at startup. Governs R8, R11. (session-settled: user-approved — chosen over prompting on every launch or omitting auto-paste: avoids disruptive permission prompts while preserving full usability)
- **Customizable global hotkey** — Default to `Option + V` and allow rebinding or resetting in Settings with explicit registration-conflict feedback. Governs R2, R15. (session-settled: user-approved — chosen over fixed `Option + V`: avoids permanent conflicts with other utilities)
- **Persistent private local storage with configurable retention** — Store history under `~/Library/Application Support/Bufer/` (`0700`/`0600`) with defaults of 500 unpinned entries, 30-day retention, and a 25 MB per-image cap, configurable in Settings. Governs R12, R13. (session-settled: user-approved — chosen over in-memory-only or count-only storage: balances multi-session utility with bounded disk usage)
- **Built-in privacy filters plus editable excluded-apps list** — Ignore concealed/transient/auto-generated pasteboard types and common password managers automatically, and let users add or remove excluded applications in Settings. Governs R14, R15. (session-settled: user-approved — chosen over fixed built-in exclusions only: lets users exclude arbitrary sensitive apps)
- **Menu-bar left click opens Settings popover** — Match `Kontext` by binding left click to the Settings popover and right click (`Control`-click) to a compact native menu including pause/resume, open history, clear history, settings, and quit. Governs R15, R16. (session-settled: user-approved — chosen over opening history on left click: keeps settings immediately accessible while `Option + V` opens history)
- **Adaptive appearance with override** — Follow macOS light/dark mode across the history panel and Settings popover using native glass materials, with a `System / Light / Dark` switch in Settings. Governs R5, R15. (session-settled: user-approved — chosen over light-only Aqua or split-theme surfaces: stays native in both system modes)
- **System-driven bilingual localization** — Ship full Russian and English string tables (`Localizable.strings` and `InfoPlist.strings`) following the macOS language without an in-app language picker. Governs R17. (session-settled: user-approved — chosen over in-app language switcher or English-only UI: matches `Kontext` conventions)
- **Shared Sparkle EdDSA public key** — Reuse the owner's existing `SUPublicEDKey` from `Kontext` and `Rusifikator` so Info.plist validation, smoke checks, and `release-checks.sh` work under the existing Keychain signing setup. Governs R18, R19. (session-settled: user-approved — chosen over empty placeholder key: enables full release-script verification immediately)

### Requirements

**Entry point and global hotkey**

- R1. `Bufer` runs as a single-process `LSUIElement` menu-bar application (`dev.gotacat.Bufer`, macOS 26+, `arm64`, SwiftPM without `.xcodeproj`) with no Dock icon and a session-wide advisory `flock` single-instance lock acquired before creating UI or background services.
- R2. A global keyboard shortcut (`Option + V` by default) toggles the floating Clipboard History panel above the active application, and Settings allows recording a new modifier-based shortcut, resetting to `Option + V`, and surfacing registration conflicts when another app holds the key combo.

**Clipboard capture and entry types**

- R3. While tracking is active, `Bufer` monitors `NSPasteboard.general` after startup without retroactively scraping pre-existing clipboard contents, and classifies captured items into five filterable types: `Text` (preserving plain text plus optional RTF/HTML payload), `Links` (valid web/URI links), `Images` (raster image data up to 25 MB stored as local blobs with generated thumbnails), `Files` (Finder file URLs with icon and POSIX path), and `Colors` (`hex`, `rgb`, and `hsl` color strings with parsed RGBA swatch).
- R4. Re-copying an existing item updates its `Last copied` timestamp, increments `Times copied`, and moves unpinned items to the top without creating duplicate rows; writing an item back to the pasteboard from `Bufer` itself does not create duplicates or falsely re-scrape as an external copy.

**Clipboard History panel and layout**

- R5. The Clipboard History panel renders as a centered floating translucent macOS glass window that adapts to the active appearance setting (`System`, `Light`, or `Dark`) and dismisses on `Esc`, focus loss, or completing a copy/paste action.
- R6. The top bar places an immediately focused live-search field (`Type to filter entries...` / localized equivalent) on the left and a type filter dropdown (`All Types`, `Text`, `Links`, `Images`, `Files`, `Colors`) on the right, filtering the list instantaneously as the user types or switches type.
- R7. The body splits into two panes: the left list groups entries under `Pinned` (when non-empty) and calendar date buckets (`Today`, `Yesterday`, then localized dates) with type icon, image thumbnail, or color swatch plus a single-line summary; the right pane shows the full preview on top (text, link, scaled image, file info/preview, or color swatch + formats) and a striped `Information` metadata table below (`Source` with app icon and name, `Type`, type-specific metrics such as `Characters`/`Words` or `Dimensions`/`Size`, `Times copied`, and `Last copied`).

**Actions, keyboard flow, and auto-paste**

- R8. The bottom floating bar shows the app badge on the left and the primary action (`Paste to <Active App>` when Accessibility is granted, or `Copy` when Accessibility is unavailable, bound to `↵`) plus `Actions` (`⌘K`) on the right.
- R9. Opening `Actions` (`⌘K`) presents keyboard-navigable commands for the selected entry: Paste (`↵`), Paste Without Formatting (`⇧↵`, strips RTF/HTML to plain text), Copy (`⌘C`, copies without pasting), Pin/Unpin (`⇧⌘P`), Open Link / Show in Finder (`⌘O`, shown when applicable), Delete Entry (`⌃X`), and Clear History (asks confirmation and preserves pinned entries).
- R10. Arrow keys (`↑`/`↓`) move selection through the filtered list while typing continues to refine the search query, `⌘1`–`⌘9` or direct click selects/triggers entries cleanly, and pinned entries stay in the top `Pinned` section immune to retention eviction and ordinary history clear.
- R11. When Accessibility (`AXIsProcessTrusted()`) is granted, primary paste writes the selected payload to `NSPasteboard.general`, closes the panel, restores focus to the previously active application, and posts a synthetic `⌘V`; when Accessibility is not granted, `↵` writes the selected payload to `NSPasteboard.general`, closes the panel, and restores focus without showing a modal system permission prompt on launch.

**Storage and privacy**

- R12. Clipboard history persists locally under `~/Library/Application Support/Bufer/` (with directory mode `0700`, files `0600`, and an environment-variable override for isolated test storage) and enforces configurable limits defaulting to 500 unpinned entries and 30 days (options: 100/200/500/1000 items; 7/30/90 days or forever).
- R13. Image payloads exceeding 25 MB are skipped rather than bloating storage, and deleting or evicting an image entry removes its orphaned blob file on disk.
- R14. `Bufer` collects zero telemetry, makes no network requests outside Sparkle update checks, never writes clipboard contents or file paths into logs, diagnostics, or error messages, ignores pasteboard entries marked with `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`, or legacy password-manager markers, and ignores copies from excluded applications (pre-populated with Apple Passwords, Keychain Access, 1Password, Bitwarden, KeePassXC, Proton Pass, Enpass, Dashlane, and LastPass, plus user-added apps).

**Menu bar, Settings popover, and system integration**

- R15. Left-clicking the menu-bar icon toggles a Settings popover containing: tracking pause/resume switch, `Open History` button, global shortcut recorder with conflict status and reset, Accessibility permission status with `Open System Settings` button, history retention limits, excluded applications editor (add/remove/reset), appearance mode (`System` / `Light` / `Dark`), Launch at Login toggle, Sparkle updates panel, and Quit button.
- R16. Right-clicking (or `Control`-clicking) the menu-bar icon opens a native menu with `Bufer <version>`, `Open History`, `Pause Tracking` / `Resume Tracking`, `Settings…` (`⌘,`), `Clear History…`, and `Quit` (`⌘Q`); when tracking is paused, the menu-bar icon visibly reflects the paused state.
- R17. All user-visible strings and the app display name (`Буфер` / `Bufer`) are localized in `ru.lproj` and `en.lproj` via explicit `Bundle.main` lookup (never `Bundle.module`), with automated parity tests enforcing identical key sets.

**Packaging, updates, and public repository standards**

- R18. `scripts/package-app.sh` builds a release `arm64`-only `dist/Bufer.app`, bundles and thins `Sparkle.framework` without headers/modules, copies `Info.plist`, `Bufer.icns`, and `ru.lproj`/`en.lproj` (`Localizable.strings`, `InfoPlist.strings`), signs inner-to-outer without `--deep`, and passes `codesign --verify --deep --strict` and static smoke checks.
- R19. Repository metadata, calendar versioning (`YY.M.D.N`), Sparkle configuration (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks = true`, `SUAutomaticallyUpdate = false`, `SUScheduledCheckInterval = 86400`), `scripts/release-checks.sh`, `scripts/smoke-test-app.sh`, `scripts/build-release-artifacts.sh`, `scripts/verify-release-artifacts.sh`, `scripts/test-release-scripts.py`, `.claude/skills/release` (symlinked at `.agents/skills/release`), `.agents/policies/compound-engineering.md`, `AGENTS.md`, `CLAUDE.md`, `DESIGN.md`, `CHANGELOG.md`, `README.md`, `README.en.md`, `docs/RELEASING.md`, and community files (`LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/`) conform to the `kontext-macos` repository standard.

### Key Flows

- F1. Capture and deduplicate clipboard item
  - **Trigger:** User copies content in any non-excluded application while tracking is active.
  - **Steps:** Monitor detects `NSPasteboard.general.changeCount` increment → checks excluded frontmost app and concealed/transient markers → classifies payload into Text/Link/Image/File/Color → computes stable content digest → either increments `Times copied` and updates `Last copied` on the existing entry or inserts a new entry and enforces retention/blob limits.
  - **Outcome:** Entry is persisted and immediately visible at the top of its section on next open.
  - **Covered by:** R3, R4, R12, R13, R14.
- F2. Recall, filter, and paste/copy via global hotkey
  - **Trigger:** User presses `Option + V` while working in an application (e.g., TextEdit).
  - **Steps:** `Bufer` records the previously active application → shows centered glass panel with focus in search field and first entry selected → user optionally types search query, changes `All Types` filter, or navigates with `↑`/`↓` → presses `↵` (or `⇧↵` for plain text, or `⌘C` for copy-only).
  - **Outcome:** Selected payload is placed on `NSPasteboard.general` without triggering duplicate re-capture, panel closes, previous app regains focus, and if Accessibility is granted and action is Paste, synthetic `⌘V` pastes into the active document.
  - **Covered by:** R2, R5, R6, R7, R8, R9, R10, R11.
- F3. Manage entries through Actions (`⌘K`)
  - **Trigger:** User presses `⌘K` or clicks `Actions` in the bottom bar.
  - **Steps:** Actions popover/menu opens over the bottom-right control → user runs Pin/Unpin, Paste Without Formatting, Copy, Open Link / Show in Finder, Delete Entry, or Clear History (confirming dialog).
  - **Outcome:** Entry state updates immediately in UI and persistent store; pinned items move into or out of the top `Pinned` section; Clear History removes only unpinned entries and frees their image blobs.
  - **Covered by:** R8, R9, R10, R12, R13.
- F4. Configure behavior via menu-bar Settings popover
  - **Trigger:** User left-clicks the menu-bar icon.
  - **Steps:** Settings popover opens under the status item → user toggles Pause Tracking, rebinds the global hotkey, inspects Accessibility status, adjusts retention limits, edits excluded apps, switches appearance theme, toggles Launch at Login, or checks for Sparkle updates.
  - **Outcome:** Settings persist immediately, status icon reflects pause state, hotkey re-registers live, and open/next panels reflect theme and policy updates.
  - **Covered by:** R2, R12, R14, R15, R16, R17.

### Acceptance Examples

- AE1. **Covers R3, R14.** Given tracking is active and an app writes text alongside `org.nspasteboard.ConcealedType` (or copies from 1Password), when the pasteboard change count increments, then `Bufer` stores no entry and logs nothing about the content.
- AE2. **Covers R3, R4.** Given a text item already exists in history with `Times copied = 1`, when the user copies the exact same text again, then no second row is created, `Times copied` becomes `2`, and `Last copied` updates.
- AE3. **Covers R3, R9.** Given a formatted RTF + plain-text entry is selected, when the user triggers `Paste Without Formatting` (`⇧↵`), then only plain text (`public.utf8-plain-text`) is written to the pasteboard.
- AE4. **Covers R9, R10, R12.** Given one pinned entry and two unpinned entries exist, when the user confirms `Clear History`, then the two unpinned entries (and any associated image blobs) are removed while the pinned entry remains intact.
- AE5. **Covers R8, R11.** Given `Bufer` does not have macOS Accessibility permission, when the user opens history from TextEdit and presses `↵` on a text entry, then the bottom primary button shows `Copy`, `Bufer` places the text on `NSPasteboard.general`, closes the panel, returns focus to TextEdit, and displays no blocking permission alert.
- AE6. **Covers R2, R15.** Given another application holds the configured shortcut, when `Bufer` attempts registration, then `Bufer` remains usable via the menu-bar popover/menu and shows a non-crashing conflict state in Settings allowing rebinding.
- AE7. **Covers R1, R18, R19.** Given `dist/Bufer.app` is built by `scripts/package-app.sh`, when a second instance launches while the first holds the session lock, then the second instance signals the running copy and exits `0` without adding a second status item.
- AE8. **Covers R6, R7.** Given entries of all five types exist (text, link, image, file, color), when the user switches the filter dropdown to `Images` or types a substring of a URL, then only matching entries appear and the right pane updates preview and `Information` metadata accordingly.

### Scope Boundaries

**Deferred for later**

- Editing stored text entries in place inside history.
- OCR text extraction from captured images.
- Reusable text snippets or template expansion.
- Custom passphrase encryption of the local history database beyond macOS user permissions (`0700`/`0600`) and FileVault.

**Outside this product's identity**

- Cloud sync, accounts, analytics, or telemetry of any kind.
- General-purpose launcher features (app launching, calculator, extensions, Finder Sync extension).
- Multi-process helper daemons or Xcode project maintenance.

### Dependencies and Assumptions

- Target environment: macOS 26+ (tested on macOS 27.2), Apple Silicon (`arm64`), Swift 6 toolchain (`swift-tools-version: 6.2`), Sparkle `2.9.4+`.
- During autonomous GUI testing without Accessibility permission granted to the newly built ad-hoc `dist/Bufer.app`, `Bufer` exercises the no-Accessibility fallback (copy + close + focus restore), while `cua-driver` verifies pasteboard contents and pasting into TextEdit; the Accessibility-enabled synthetic `⌘V` path is covered by automated unit tests with injected paste/trust protocols.
- In `scripts/release-checks.sh`, Sparkle's `generate_appcast` / `sign_update` accesses the owner's existing `ed25519` login Keychain item; unattended execution must guard that call with a timeout so an interactive Keychain prompt surfaces as a clean blocker rather than hanging indefinitely.

### Sources

- Reference repository `kontext-macos`: SwiftPM no-`Bundle.module` localization, `scripts/package-app.sh` inner-to-outer signing and Sparkle thinning, `scripts/release-checks.sh`, `scripts/release-metadata.sh`, `scripts/build-release-artifacts.sh`, `scripts/verify-release-artifacts.sh`, `scripts/smoke-test-app.sh`, `scripts/test-release-scripts.py`, `.claude/skills/release`, `.agents/policies/compound-engineering.md`, `DESIGN.md`, and public repository files.
- Reference repository `rusifikator-macos`: single-process `LSUIElement` app structure, `main.swift` early `SingleInstanceGate` entry, `AppDelegate` graceful shutdown and `NSStatusItem` left/right click routing.
- Visual reference: Raycast Clipboard History panel layout (floating native glass window, top search + `All Types` dropdown, split list with date headers + right preview + striped `Information` table, bottom floating pills with app badge, `Paste to <App> ↵`, and `Actions ⌘K`).
