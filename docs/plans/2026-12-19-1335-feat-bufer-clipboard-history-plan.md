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
- **Means:** Single-process Swift 6 SwiftPM menu-bar app (`BuferCore` library + `Bufer` executable) with local atomic JSON/blob storage, Carbon `RegisterEventHotKey` global shortcut, floating native glass `NSPanel`, and `kontext-macos`-grade packaging and release automation (KTD1, KTD2, KTD3, KTD8).
- **Product Authority:** This Product Contract owns v1 user-facing behavior, scope boundaries, and privacy invariants. Repository structure, packaging, localization, versioning, Sparkle updates, and release-script conventions inherit from the sibling `kontext-macos` and `rusifikator-macos` repositories.
- **Execution Profile:** Local-only delivery on `main` (no remote push, PR, or publication). One fresh implementation pass and atomic commit per unit (`U1`–`U7`), followed by stage acceptance, one simplification pass, independent code review, review fixes, release-check validation, and end-to-end `cua-driver` GUI verification.
- **Stop Conditions:** Stop only on an unrecoverable build/toolchain blocker, an invalidated settled decision, or a macOS permission/Keychain gate that requires human interaction (record the exact blocker without looping).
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
- **Persistent private local storage with configurable retention** — Store history under `~/Library/Application Support/Bufer/` (`0700`/`0600`) with configurable defaults of 500 unpinned entries and 30-day retention, plus a fixed 25 MB per-image safeguard. Governs R12, R13. (session-settled: user-approved — chosen over in-memory-only or count-only storage: balances multi-session utility with bounded disk usage)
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
- R14. `Bufer` collects zero telemetry, makes no network requests outside Sparkle update checks (link previews render strictly locally from parsed URL components and system icons — never `LPMetadataProvider`, favicon fetches, or `AsyncImage`), never writes clipboard contents or file paths into logs, diagnostics, or error messages, ignores pasteboard entries marked with `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`, or legacy password-manager markers (`com.agilebits.onepassword`, `de.petermaurer.TransientPasteboardType`, `com.typeit4me.clipping`, `Pasteboard generator type`), and ignores copies from excluded applications (pre-populated with Apple Passwords, Keychain Access, 1Password, Bitwarden, KeePassXC, Proton Pass, Enpass, Dashlane, and LastPass, plus user-added apps).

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
- AE6. **Covers R2, R15.** Given Carbon reports a shortcut conflict (`eventHotKeyExistsErr`) or disallowed modifier status (`eventInternalErr`) when `Bufer` attempts registration, then `Bufer` remains usable via the menu-bar popover/menu and shows a non-crashing conflict/disallowed status in Settings allowing rebinding.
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

**Considered and not built**

- SQLite database with FTS5 full-text index: unnecessary for a 100–1000 item local cap; atomic JSON manifest plus disk blobs avoids C-interop concurrency friction and WAL/SHM permission edge cases (revisit only if item cap exceeds 10,000).
- In-process `CGEventTap` global hotkey interceptor: requires Input Monitoring / Accessibility before the hotkey even works, violating R2/R11; Carbon `RegisterEventHotKey` works with zero special permissions.

### Dependencies and Assumptions

- Target environment: macOS 26+ (verified on macOS 27.2), Apple Silicon (`arm64`), Swift 6 toolchain (`swift-tools-version: 6.2`), Sparkle `2.9.4+`.
- During autonomous GUI testing without Accessibility permission granted to the newly built ad-hoc `dist/Bufer.app`, `Bufer` exercises the no-Accessibility fallback (copy + close + focus restore), while `cua-driver` verifies pasteboard contents and pasting into TextEdit; the Accessibility-enabled synthetic `⌘V` path is covered by automated unit tests with injected paste/trust protocols.
- In `scripts/release-checks.sh`, Sparkle's `generate_appcast` / `sign_update` accesses the owner's existing `ed25519` login Keychain item; unattended execution guards those calls with a configurable timeout (`BUFER_KEYCHAIN_TIMEOUT_SECONDS`) so an interactive Keychain prompt surfaces as a clean failure rather than hanging indefinitely.

### Sources

- Reference repository `kontext-macos`: SwiftPM no-`Bundle.module` localization, `scripts/package-app.sh` inner-to-outer signing and Sparkle thinning, `scripts/release-checks.sh`, `scripts/release-metadata.sh`, `scripts/build-release-artifacts.sh`, `scripts/verify-release-artifacts.sh`, `scripts/smoke-test-app.sh`, `scripts/test-release-scripts.py`, `.claude/skills/release`, `.agents/policies/compound-engineering.md`, `DESIGN.md`, and public repository files.
- Reference repository `rusifikator-macos`: single-process `LSUIElement` app structure, `main.swift` early `SingleInstanceGate` entry, `AppDelegate` graceful `.terminateLater` shutdown and `NSStatusItem` left/right click routing.
- Visual reference: Raycast Clipboard History panel layout (floating native glass window, top search + `All Types` dropdown, split list with date headers + right preview + striped `Information` table, bottom floating pills with app badge, `Paste to <App> ↵`, and `Actions ⌘K`).

---

## Planning Contract

### Key Technical Decisions

- KTD1. **Two-target single-process SwiftPM layout (`BuferCore` + `Bufer`, no `.xcodeproj`)** — Split pure domain logic (models, classification, privacy filter, persistence, search/grouping, config, localization) into `BuferCore` and macOS AppKit/SwiftUI/Carbon/Sparkle integration into `Bufer` executable with `exclude: ["Resources"]` and `@executable_path/../Frameworks` rpath. Keeps unit tests fast and deterministic without launching AppKit while remaining a single-process `.app` bundle. Covers R1, R17, R18.
- KTD2. **Atomic JSON manifest plus `0600` payload blobs in `~/Library/Application Support/Bufer/`** — Store `config.json` and `history.json` via POSIX `openat(..., O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)` + `fchmod(0o600)` + `rename` inside a `0700` support directory (overridable via validated absolute `BUFER_DATA_DIR`). Store image payloads (`blobs/<uuid>.png`), pre-rendered thumbnails (`blobs/<uuid>.thumb.png`), and rich text (`blobs/<uuid>.rtf` / `.html`) as separate `0600` files so list scrolling stays fast and deletion/eviction unlinks orphaned blobs cleanly. Covers R3, R12, R13.
- KTD3. **Carbon `RegisterEventHotKey` with `kEventHotKeyExclusive`, `-9868` handling, wake re-registration, and Swift 6 trampoline** — Register the global shortcut via Carbon `InstallEventHandler` + `RegisterEventHotKey(..., OptionBits(kEventHotKeyExclusive), ...)` on a `@MainActor` `HotkeyManager` with a non-capturing C callback that extracts only the numeric `EventHotKeyID` before hopping to `@MainActor`. Map `-9878` (`eventHotKeyExistsErr`) to `.conflict`, `-9868` (`eventInternalErr`) to `.disallowedBySystem` with localized guidance, and re-register on `NSWorkspace.didWakeNotification`. On rebind, register the new shortcut with a fresh ID before unregistering the old one so failed rebinds keep the previous working shortcut intact. Covers R2, AE6.
- KTD4. **Privacy-first `NSPasteboard` monitoring with `accessBehavior` state machine, Swift 6 background image encoding, and anti-echo** — Poll `NSPasteboard.general` on a `0.35s` main-runloop timer (`0.1s` tolerance), seeding `lastChangeCount` on start and on resume from pause so pre-existing clipboard contents are never scraped. Handle `NSPasteboard.AccessBehavior` explicitly: `.alwaysAllow` reads normally; `.default` attempts read and transitions cleanly if macOS flips to `.ask`/`.alwaysDeny`; `.ask` and `.alwaysDeny` advance `lastChangeCount` without reading payloads (never looping system alerts) and surface clipboard-access status in Settings. Inspect all item types for concealed/transient/auto-generated markers before reading payload data, check frontmost bundle ID against excluded apps (best-effort attribution; privacy markers remain the primary guard), snapshot immutable `Sendable` `Data`/`String` values on `@MainActor`, and run PNG encoding (preferring `public.png`, otherwise `CGImageSource`/`CGImageDestination` off `@MainActor`, capping encoded PNG size at 25 MB and hashing the encoded PNG) plus thumbnail generation off the main actor. Own writes record their resulting `changeCount` so `Bufer` never duplicates or double-counts its own copies. Covers R3, R4, R13, R14, AE1, AE2.
- KTD5. **Floating glass `NSPanel` with clean focus handover and private-state `CGEvent` paste** — Present Clipboard History in a borderless activatable `NSPanel` (`canBecomeKey = true`, `.floating`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`) backed by native macOS glass material and adaptive appearance (`System`/`Light`/`Dark`). Capture the prior non-`Bufer` `NSRunningApplication` before activation (including entry from Settings). Use a scoped local `.keyDown` monitor while the panel is key (preserving IME marked text, child menus, and confirmation alerts). On paste, write payload to pasteboard, close panel, yield activation (`NSApp.yieldActivation(to:)` + `target.activate(from: .current, options: [])`), wait boundedly for target PID frontmost confirmation and release of held physical modifiers (`CGEventSource.flagsState`), verify `AXIsProcessTrusted() && CGPreflightPostEventAccess()` and unchanged pasteboard/target, then post `kVK_ANSI_V` down/up using `CGEventSource(stateID: .privateState)` with explicit `.maskCommand` (so `⇧↵` never delivers `⇧⌘V`); without trust, complete cleanly as copy-only. Covers R5, R8, R10, R11, AE5.
- KTD6. **Single-instance advisory `flock` with idempotent activation** — Acquire `~/Library/Application Support/Bufer/<bundle-id>.instance.lock` (`O_NOFOLLOW`, `0o600`, `LOCK_EX | LOCK_NB`) in `main.swift` before creating `NSApplication` or `AppDelegate`. Secondary copies post `DistributedNotificationCenter` activation retries and exit `0`; the primary handles activation idempotently (`showSettings()`, never toggling) so retries do not flicker UI. `BUFER_DATA_DIR` also scopes the lock directory for isolated smoke and GUI runs. Covers R1, AE7.
- KTD7. **Explicit `Bundle.main` dual-table localization (`Localizable.strings` + `InfoPlist.strings`)** — Keep `CFBundleDisplayName = Bufer` and `CFBundleName = Bufer` in base `Bufer-Info.plist`, localize both in `ru.lproj/InfoPlist.strings` (`Буфер`) and `en.lproj/InfoPlist.strings` (`Bufer`), and resolve all UI strings via `BuferLocalization.localized(_:bundle:value:)` using `.main` (never `Bundle.module`). Enforce zero duplicate keys, exact `ru`/`en` key parity, and printf format-specifier parity via `LocalizationParityTests`. Covers R17.
- KTD8. **Strict inner-to-outer packaging and Keychain-timeout release scripts** — Adapt `kontext-macos`'s `package-app.sh` (Sparkle pre-copy tree check, `arm64`-only `lipo -thin`, header/module stripping, `strip -x`, explicit copy of `Bufer.icns` and both `.strings` tables per `ru`/`en`, inner-to-outer `codesign` preserving `--options runtime` on Sparkle helpers, never `--deep` on sign, static smoke check before replacing `dist/Bufer.app`) for a single-process bundle without `.appex`. Wrap `generate_appcast` and `sign_update` in `build-release-artifacts.sh` and `verify-release-artifacts.sh` with a bounded timeout (`BUFER_KEYCHAIN_TIMEOUT_SECONDS`, default 20s) so headless runs fail fast instead of hanging on a Keychain prompt. Covers R18, R19.

### High-Level Technical Design

#### Component Topology

```mermaid
flowchart TB
  Main["main.swift (SingleInstanceGate flock)"] --> AppDelegate
  AppDelegate --> StatusItem["NSStatusItem (Left: Popover / Right: Menu)"]
  AppDelegate --> HotkeyManager["HotkeyManager (Carbon kEventHotKeyExclusive)"]
  AppDelegate --> ClipboardMonitor["ClipboardMonitor (NSPasteboard + PrivacyFilter)"]
  AppDelegate --> PanelController["ClipboardPanelController (Floating Glass NSPanel)"]
  AppDelegate --> SettingsPopover["SettingsView (NSPopover)"]
  AppDelegate --> Updater["SparkleUpdaterService + LoginItemController"]
  ClipboardMonitor --> HistoryStore["HistoryStore (history.json + blobs/ 0600)"]
  PanelController --> HistoryViewModel["HistoryViewModel (Search, Filter, Group, Actions)"]
  HistoryViewModel --> HistoryStore
  HistoryViewModel --> PasteDispatcher["PasteDispatcher (Yield Focus + Guarded CGEvent Cmd+V)"]
  SettingsPopover --> SettingsViewModel["SettingsViewModel"]
  SettingsViewModel --> ConfigStore["BuferConfigStore (config.json 0600)"]
  SettingsViewModel --> HotkeyManager
  SettingsViewModel --> HistoryStore
  SettingsViewModel --> Updater
```

#### Recall and Paste Lifecycle

```mermaid
sequenceDiagram
  participant User
  participant ActiveApp as Active App (e.g. TextEdit)
  participant Hotkey as HotkeyManager
  participant Panel as ClipboardPanelController
  participant Paste as PasteDispatcher
  participant Monitor as ClipboardMonitor
  User->>Hotkey: Press Option + V
  Hotkey->>Panel: Toggle panel (capture ActiveApp)
  Panel->>User: Focus search field, select first entry
  User->>Panel: Search / Filter / Navigate / Press Return
  Panel->>Monitor: Register self-write suppression
  Panel->>Paste: Execute Paste (or Copy / Plain-Text Paste)
  Paste->>ActiveApp: Write NSPasteboard, close panel, yieldActivation
  alt AXIsProcessTrusted and CGPreflightPostEventAccess and Paste action
    Paste->>ActiveApp: Verify frontmost PID & unchanged pasteboard, post Cmd+V
  else Untrusted or Copy action
    Paste-->>User: Copy-only complete (no permission prompt)
  end
```

### Output Structure

```text
bufer-macos/
├── Package.swift
├── AGENTS.md
├── CLAUDE.md
├── DESIGN.md
├── README.md
├── README.en.md
├── CHANGELOG.md
├── LICENSE
├── CONTRIBUTING.md
├── SECURITY.md
├── CODE_OF_CONDUCT.md
├── .gitignore
├── .agents/
│   ├── policies/compound-engineering.md
│   └── skills/release -> ../../.claude/skills/release
├── .claude/skills/release/
│   ├── SKILL.md
│   └── references/checks.md
├── .github/
│   ├── ISSUE_TEMPLATE/{bug_report.yml,feature_request.yml,config.yml}
│   └── PULL_REQUEST_TEMPLATE.md
├── docs/
│   ├── RELEASING.md
│   └── plans/2026-12-19-1335-feat-bufer-clipboard-history-plan.md
├── scripts/
│   ├── build-release-artifacts.sh
│   ├── make-dmg.sh
│   ├── next-version.sh
│   ├── package-app.sh
│   ├── release-checks.sh
│   ├── release-metadata.sh
│   ├── smoke-test-app.sh
│   ├── test-release-scripts.py
│   └── verify-release-artifacts.sh
├── Sources/
│   ├── BuferCore/
│   │   ├── BuferConstants.swift
│   │   ├── BuferLocalization.swift
│   │   ├── BuferConfig.swift
│   │   ├── ClipboardItem.swift
│   │   ├── ColorParser.swift
│   │   ├── ContentClassifier.swift
│   │   ├── HistoryQuery.swift
│   │   ├── HistoryStore.swift
│   │   ├── HotkeyDescriptor.swift
│   │   └── PrivacyFilter.swift
│   └── Bufer/
│       ├── main.swift
│       ├── App/{AppDelegate,AppMetadata,AppTheme,BuferApp,PopoverLayout}.swift
│       ├── Components/{ButtonStyles,ScreenHeader,ShortcutRecorderView}.swift
│       ├── History/{ActionsMenuView,ClipboardHistoryView,ClipboardPanelController,EntryInformationView,EntryPreviewView,EntryRowView,HistoryViewModel}.swift
│       ├── Settings/{SettingsView,SettingsViewModel}.swift
│       ├── System/{ClipboardMonitor,HotkeyManager,LoginItemController,PasteDispatcher,SingleInstance}.swift
│       ├── Updates/{SparkleUpdaterService,UpdateErrorMapping,UpdateState,UpdateViewModel}.swift
│       └── Resources/
│           ├── Bufer-Info.plist
│           ├── Bufer.icns
│           ├── en.lproj/{Localizable.strings,InfoPlist.strings}
│           └── ru.lproj/{Localizable.strings,InfoPlist.strings}
└── Tests/BuferTests/
    ├── AppDelegateTests.swift
    ├── AppMetadataAndUpdateTests.swift
    ├── ClipboardMonitorTests.swift
    ├── ColorParserAndClassifierTests.swift
    ├── HistoryQueryTests.swift
    ├── HistoryStoreTests.swift
    ├── HistoryViewModelTests.swift
    ├── HotkeyManagerTests.swift
    ├── LocalizationParityTests.swift
    ├── LoginItemControllerTests.swift
    ├── PasteDispatcherTests.swift
    ├── PrivacyFilterAndConfigTests.swift
    ├── SettingsViewModelTests.swift
    ├── SingleInstanceTests.swift
    └── TestHelpers.swift
```

### System-Wide Impact

- **Privacy and local storage hygiene:** All user history, blobs, and settings live inside a `0700` directory with `0600` regular files (`O_NOFOLLOW`). Zero clipboard text, paths, or image data reach `os_log`, `stderr`, error banners, or diagnostics.
- **macOS 26 pasteboard access and frontmost attribution:** Public `NSPasteboard` does not expose an authoritative source PID; attributing `frontmostApplication` at poll time is best-effort, so privacy markers (`ConcealedType`, `TransientType`, `AutoGeneratedType`) are checked on every pasteboard item before reading payloads. Denied macOS pasteboard access is detected once per `changeCount` and surfaced calmly in Settings.
- **Test and smoke isolation:** Supporting `BUFER_DATA_DIR` keeps `smoke-test-app.sh` and `cua-driver` GUI tests completely isolated from `~/Library/Application Support/Bufer/` and prevents scraping or mutating the user's real history store.

### Risks and Dependencies

- **Risk: Keychain prompt hangs unattended `release-checks.sh`.** Mitigated in U6 by wrapping `generate_appcast` and `sign_update` with `BUFER_KEYCHAIN_TIMEOUT_SECONDS` (default 20s) and testing timeout handling in `test-release-scripts.py`.
- **Risk: `NSPanel` search field loses keyboard focus or swallows arrow/shortcut keys.** Mitigated in U4 by using an activatable `NSPanel`, explicit first-responder focus on open, and a panel-scoped local `.keyDown` monitor that preserves IME composition and yields to open menus/alerts.
- **Risk: Ad-hoc build lacks Accessibility permission during autonomous GUI testing.** Expected by contract (AE5): GUI verification tests the silent copy-only fallback end-to-end with TextEdit plus `cua-driver` paste verification, while U2 unit tests cover the trusted synthetic `⌘V` dispatch and cancellation guards.
- **Risk: Repo hygiene scanner fails on local home paths or stray base64 tokens.** Mitigated by keeping every tracked file (including this plan, docs, and tests) free of local `/Users/<real-user>/` paths and verifying with `scripts/release-checks.sh`.

---

## Implementation Units

### U1. Package Scaffold, Core Domain Models, Localization, and Private Persistence

- **Goal:** Establish the SwiftPM package, `BuferCore` domain/storage/classification/privacy/query engine, localized string tables (`ru`/`en`), app plist/icon assets, and unit tests.
- **Requirements:** R1, R3, R4, R6, R7, R12, R13, R14, R17, AE1, AE2, AE3, AE4, AE8.
- **Dependencies:** None.
- **Files:**
  - `Package.swift`
  - `.gitignore`
  - `.agents/policies/compound-engineering.md`
  - `Sources/BuferCore/BuferConstants.swift`
  - `Sources/BuferCore/BuferLocalization.swift`
  - `Sources/BuferCore/HotkeyDescriptor.swift`
  - `Sources/BuferCore/BuferConfig.swift`
  - `Sources/BuferCore/ClipboardItem.swift`
  - `Sources/BuferCore/ColorParser.swift`
  - `Sources/BuferCore/ContentClassifier.swift`
  - `Sources/BuferCore/PrivacyFilter.swift`
  - `Sources/BuferCore/HistoryStore.swift`
  - `Sources/BuferCore/HistoryQuery.swift`
  - `Sources/Bufer/Resources/Bufer-Info.plist`
  - `Sources/Bufer/Resources/Bufer.icns`
  - `Sources/Bufer/Resources/en.lproj/Localizable.strings`
  - `Sources/Bufer/Resources/en.lproj/InfoPlist.strings`
  - `Sources/Bufer/Resources/ru.lproj/Localizable.strings`
  - `Sources/Bufer/Resources/ru.lproj/InfoPlist.strings`
  - `Sources/Bufer/main.swift` (minimal compiling stub replaced in U2)
  - `Tests/BuferTests/TestHelpers.swift`
  - `Tests/BuferTests/ColorParserAndClassifierTests.swift`
  - `Tests/BuferTests/PrivacyFilterAndConfigTests.swift`
  - `Tests/BuferTests/HistoryStoreTests.swift`
  - `Tests/BuferTests/HistoryQueryTests.swift`
  - `Tests/BuferTests/LocalizationParityTests.swift`
- **Approach:**
  1. Mirror `kontext-macos/Package.swift` (`swift-tools-version: 6.2`, `.macOS(.v26)`, Swift 6 mode, Sparkle `2.9.4+`, `exclude: ["Resources"]`, `@executable_path/../Frameworks` rpath) without the FinderSync target (KTD1).
  2. Implement `BuferConstants` resolving `~/Library/Application Support/Bufer/` with validated `BUFER_DATA_DIR` override and private `0700` directory creation (`O_NOFOLLOW`).
  3. Implement `ColorParser` (`#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, `rgb(...)`, `rgba(...)`, `hsl(...)`, `hsla(...)` → normalized RGBA + HEX/RGB/HSL formatted outputs) and `ContentClassifier` with explicit classification priority `file URLs` (multi-file Finder copy stored as one entry with all URLs) → `image` (nonisolated `CGImageSource`/`CGImageDestination` PNG transcoding + thumbnail generation, hashing encoded PNG, enforcing 25 MB cap on encoded PNG) → `color` (entire trimmed string matches valid color) → `link` (entire trimmed string is a single valid `http`/`https`/`mailto`/etc. URI) → `text` (plain text + optional RTF/HTML) with character/word/dimension/byte-size metrics and SHA-256 content digests (R3, R7, KTD4).
  4. Implement `PrivacyFilter` rejecting `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`, `com.agilebits.onepassword`, `de.petermaurer.TransientPasteboardType`, `com.typeit4me.clipping`, `Pasteboard generator type`, and excluded bundle IDs pre-populated with exact defaults (`com.apple.Passwords`, `com.apple.keychainaccess`, `com.1password.1password`, `com.agilebits.onepassword7`, `com.bitwarden.desktop`, `org.keepassxc.keepassxc`, `me.proton.pass.electron`, `in.sinew.Enpass-Desktop`, `com.dashlane.Dashlane`, `com.lastpass.LastPass`) plus custom entries (R14).
  5. Implement `BuferConfigStore` and `HistoryStore` using atomic `0600` temp-file-and-rename writes, `blobs/` storage for images (25 MB max per R13), thumbnails, and RTF/HTML payloads, deduplication updating `timesCopied` and `lastCopiedAt` (R4), retention pruning by count (100/200/500/1000, default 500) and age (7/30/90 days/forever, default 30 days) sparing pinned entries, and orphaned blob cleanup (KTD2, R12, R13).
  6. Implement `HistoryQuery` for instantaneous search (text, URL, filename, source app name, color string), type filtering, `Pinned` section ordering, and localized date bucket grouping (`Today`, `Yesterday`, older dates).
  7. Create `Bufer-Info.plist` (calendar version for today `26.12.19.1`, `dev.gotacat.Bufer`, `LSUIElement = true`, `LSMinimumSystemVersion = 26.0`, `SUFeedURL = https://github.com/xonika9/bufer-macos/releases/latest/download/appcast.xml`, shared `SUPublicEDKey` from `kontext-macos`, `SUEnableAutomaticChecks = true`, `SUAutomaticallyUpdate = false`, `SUScheduledCheckInterval = 86400`), generate a crisp multi-resolution `Bufer.icns` (amber/orange clipboard macOS icon via CoreGraphics + `iconutil`), and author complete `ru`/`en` `Localizable.strings` and `InfoPlist.strings` (KTD7).
- **Patterns to follow:** `kontext-macos/Sources/KontextCore/KontextLocalization.swift`, `kontext-macos/Sources/KontextCore/KontextConfig.swift`, `kontext-macos/Tests/KontextTests/LocalizationParityTests.swift`.
- **Test scenarios:**
  - Covers AE1: `PrivacyFilter` rejects concealed, transient, auto-generated, legacy password-manager types, and default/custom excluded bundle IDs while allowing normal apps.
  - Covers AE2: `HistoryStore` deduplicates identical copies by incrementing `timesCopied`, updating `lastCopiedAt`, moving unpinned items to the top, and keeping pinned items pinned.
  - Covers AE3: `ContentClassifier` preserves plain text alongside RTF/HTML blob references and exposes plain-text-only extraction.
  - Covers AE4: `HistoryStore.clearUnpinned()` removes all unpinned entries and unlinks their image/rich-text blobs while keeping pinned entries and their blobs intact.
  - Covers AE8: `HistoryQuery` filters by type (`all`, `text`, `link`, `image`, `file`, `color`), matches case-insensitive substrings across text/URL/filename/source/color, and separates `Pinned`, `Today`, `Yesterday`, and older date groups.
  - Edge cases: `ColorParser` parses 3/4/6/8-digit hex, rgb/rgba, hsl/hsla and rejects invalid strings; `HistoryStore` skips images > 25 MB, enforces count and age retention on unpinned items only, enforces `0700`/`0600` permissions, and recovers cleanly from missing files; `LocalizationParityTests` rejects duplicate keys, missing keys, empty values, or mismatched format specifiers across both `Localizable.strings` and `InfoPlist.strings`.
- **Verification:** `swift build` and `swift test` pass in `bufer-macos` with all `BuferCore` and localization parity tests green.

### U2. System Services: Single Instance, Global Hotkey, Pasteboard Monitor, Auto-Paste, Login Item, and Sparkle Updates

- **Goal:** Implement all macOS system-integration services with protocol seams for deterministic Swift 6 testing.
- **Requirements:** R1, R2, R3, R4, R11, R14, R15, R19, AE1, AE2, AE5, AE6, AE7.
- **Dependencies:** U1.
- **Files:**
  - `Sources/Bufer/main.swift`
  - `Sources/Bufer/App/AppMetadata.swift`
  - `Sources/Bufer/App/BuferApp.swift`
  - `Sources/Bufer/System/SingleInstance.swift`
  - `Sources/Bufer/System/HotkeyManager.swift`
  - `Sources/Bufer/System/ClipboardMonitor.swift`
  - `Sources/Bufer/System/PasteDispatcher.swift`
  - `Sources/Bufer/System/LoginItemController.swift`
  - `Sources/Bufer/Updates/UpdateState.swift`
  - `Sources/Bufer/Updates/UpdateErrorMapping.swift`
  - `Sources/Bufer/Updates/SparkleUpdaterService.swift`
  - `Sources/Bufer/Updates/UpdateViewModel.swift`
  - `Tests/BuferTests/SingleInstanceTests.swift`
  - `Tests/BuferTests/HotkeyManagerTests.swift`
  - `Tests/BuferTests/ClipboardMonitorTests.swift`
  - `Tests/BuferTests/PasteDispatcherTests.swift`
  - `Tests/BuferTests/LoginItemControllerTests.swift`
  - `Tests/BuferTests/AppMetadataAndUpdateTests.swift`
- **Approach:**
  1. Port `SingleInstance.swift` from `rusifikator-macos` hardened with `kontext-macos`'s `0700`/`0600`/`O_NOFOLLOW` lock checks and `BuferConstants.supportDirectoryURL()` so `BUFER_DATA_DIR` isolates locks (KTD6).
  2. Implement `HotkeyManager` with Carbon `RegisterEventHotKey` + `kEventHotKeyExclusive` (KTD3), injectable backend protocol for tests, conflict/disallowed states (`registered`, `conflict` for `-9878`, `disallowedBySystem` for `-9868`, `failed`), `NSWorkspace.didWakeNotification` re-registration, atomic register-new-before-unregister-old rebinding, and reset to `Option + V`.
  3. Implement `ClipboardMonitor` with injectable pasteboard/workspace protocols and a `0.35s` (`0.1s` tolerance) main-runloop timer: seed `lastChangeCount` on start and resume (never scraping pre-existing clipboard), handle all four `NSPasteboard.AccessBehavior` states (`.alwaysAllow`, `.default`, `.ask`, `.alwaysDeny` — never polling payload on `.ask`/`.alwaysDeny`), ignore self-writes via tracked `changeCount`, inspect privacy markers before payload extraction, snapshot `Sendable` `Data`/`String` on MainActor, encode PNG + thumbnails off-main via `CGImageSource`/`CGImageDestination`, and persist via `HistoryStore` (KTD4).
  4. Implement `PasteDispatcher` with injectable trust/activation/modifier-state/event-posting protocols: write full payload (plain + RTF/HTML, URL, image, file URLs) or plain-text-only payload to `NSPasteboard`, suppress monitor echo, close panel, yield activation to captured `NSRunningApplication`, wait boundedly for target frontmost confirmation and release of held modifiers, verify `AXIsProcessTrusted() && CGPreflightPostEventAccess()` and unchanged pasteboard/target before posting `kVK_ANSI_V` + `.maskCommand` via `CGEventSource(stateID: .privateState)`; otherwise finish silently as copy-only (KTD5).
  5. Port `LoginItemController` and Sparkle `Updates/*` from `kontext-macos`, updating bundle IDs and localization keys to `Bufer`.
- **Patterns to follow:** `rusifikator-macos/Sources/Rusifikator/main.swift`, `kontext-macos/Sources/Kontext/System/LoginItemController.swift`, `kontext-macos/Sources/Kontext/Updates/*`.
- **Test scenarios:**
  - Covers AE7: `SingleInstanceGate` acquires primary lock, signals running instance on secondary launch and returns `.secondary`, delivers buffered activation request once handler attaches, and refuses symlink/foreign lock paths.
  - Covers AE6: `HotkeyManager` maps `-9878` (`eventHotKeyExistsErr`) to `.conflict`, `-9868` (`eventInternalErr`) to `.disallowedBySystem`, re-registers on wake notification, keeps the previous shortcut registered if rebinding fails, and skips redundant re-registration when the shortcut is unchanged.
  - Covers AE1 & AE2: `ClipboardMonitor` does not capture initial pasteboard state at start or resume, ignores self-writes, drops concealed/transient/excluded-app copies before reading content, deduplicates repeated external copies, and handles all four `accessBehavior` states (verifying `.ask` and `.alwaysDeny` never read payloads or loop alerts).
  - Covers AE5: `PasteDispatcher` writes payload and restores focus without posting `CGEvent` when Accessibility/post-event access is denied; posts `⌘V` down/up when trusted and target becomes frontmost; cancels synthetic `⌘V` if target terminates, focus shifts elsewhere, or pasteboard changes before activation completes; writes plain text only for Paste Without Formatting.
  - `LoginItemController` and `UpdateViewModel` / `UpdateErrorMapping` verify login item status/LaunchAgent fallback, updater configuration validation, and Sparkle error mapping.
- **Verification:** `swift build` and `swift test` pass covering all U1 and U2 test suites.

### U3. Adaptive Theme, Reusable Controls, and Settings Popover

- **Goal:** Build the adaptive Light/Dark/System visual system and the menu-bar Settings popover covering all user-facing configuration, permissions, and update controls.
- **Requirements:** R2, R5, R12, R14, R15, R17, AE6.
- **Dependencies:** U1, U2.
- **Files:**
  - `Sources/Bufer/App/AppTheme.swift`
  - `Sources/Bufer/App/PopoverLayout.swift`
  - `Sources/Bufer/Components/ButtonStyles.swift`
  - `Sources/Bufer/Components/ScreenHeader.swift`
  - `Sources/Bufer/Components/ShortcutRecorderView.swift`
  - `Sources/Bufer/Settings/SettingsViewModel.swift`
  - `Sources/Bufer/Settings/SettingsView.swift`
  - `Tests/BuferTests/SettingsViewModelTests.swift`
- **Approach:**
  1. Define adaptive semantic colors in `AppTheme` (resolving cleanly in Light and Dark appearances via `NSColor(name:dynamicProvider:)` and native glass/material helpers) rather than fixed `.aqua`.
  2. Implement `ShortcutRecorderView` capturing a modifier + key combination cleanly (`Esc` cancels recording without changing shortcut, requires at least one of `⌘`/`⌃`/`⌥` so bare `⇧` cannot hijack uppercase typing, displays conflict/disallowed status and one-click Reset to `Option + V`).
  3. Implement `SettingsViewModel` coordinating `BuferConfigStore`, `HotkeyManager`, `ClipboardMonitor` (pause/resume + pasteboard access state), `HistoryStore` (clear history with confirmation, retention updates), Accessibility trust check + System Settings deep link (`x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`), excluded apps add/remove/reset (`NSOpenPanel` picking `.app` bundles), appearance switching (`System`/`Light`/`Dark`), `LoginItemController`, and `UpdateViewModel`.
  4. Build `SettingsView` inside a clean `420 × 540` scrollable popover matching `kontext-macos`'s visual polish (`ScreenHeader` with `Open History` action, grouped surface cards, clear accessibility identifiers/labels, footer with version and Quit).
- **Patterns to follow:** `kontext-macos/Sources/Kontext/Settings/SettingsView.swift`, `kontext-macos/Sources/Kontext/Components/*`.
- **Test scenarios:**
  - `SettingsViewModel` toggles tracking pause, updates hotkey and surfaces conflict errors, resets shortcut to `Option + V`, persists history limit and retention changes (triggering immediate pruning), adds/deduplicates/removes/resets excluded bundle IDs, updates appearance mode, triggers clear-unpinned history, refreshes Accessibility trust status, and exposes Launch at Login and Sparkle update state.
- **Verification:** `swift build` and `swift test` pass with `SettingsViewModelTests` green.

### U4. Floating Glass Clipboard History Panel, Previews, Information Pane, and `⌘K` Actions

- **Goal:** Build the Raycast Clipboard History–inspired floating glass panel with instant search, type filter, grouped entry list, rich right-hand previews, striped `Information` table, floating bottom pill bar, and keyboard-navigable `⌘K` Actions menu.
- **Requirements:** R3, R4, R5, R6, R7, R8, R9, R10, R11, R17, AE3, AE4, AE5, AE8.
- **Dependencies:** U1, U2, U3.
- **Files:**
  - `Sources/Bufer/History/HistoryViewModel.swift`
  - `Sources/Bufer/History/ClipboardPanelController.swift`
  - `Sources/Bufer/History/ClipboardHistoryView.swift`
  - `Sources/Bufer/History/EntryRowView.swift`
  - `Sources/Bufer/History/EntryPreviewView.swift`
  - `Sources/Bufer/History/EntryInformationView.swift`
  - `Sources/Bufer/History/ActionsMenuView.swift`
  - `Tests/BuferTests/HistoryViewModelTests.swift`
- **Approach:**
  1. Implement `HistoryViewModel` managing live search query, selected `ClipboardFilterType` (`all`, `text`, `link`, `image`, `file`, `color`), grouped sections (`Pinned`, `Today`, `Yesterday`, formatted dates), selected item ID, keyboard movement (`↑`/`↓`), `Actions` menu visibility and keyboard selection, Clear History confirmation state, active target app name + icon + Accessibility status (switching primary button label between `Paste to <App>` and `Copy`), and action dispatch (`paste`, `pastePlainText`, `copy`, `togglePin`, `openOrReveal`, `deleteSelected`, `confirmClearHistory`).
  2. Implement `ClipboardPanelController` owning a borderless activatable floating `NSPanel` (`760 × 490`, centered on the screen containing the pointer/active window, slightly above vertical midpoint), applying the active `AppearanceMode` (`nil` / `.aqua` / `.darkAqua`), backing the window with native macOS translucent glass + rounded continuous corners, tracking `previousApplication`, auto-focusing the search field on open, handling `windowDidResignKey` dismissal (suppressed while Clear History confirmation alert is active), and installing/removing a panel-scoped `.keyDown` monitor (`↑`/`↓`, `↵`, `⇧↵`, `⌘C`, `⌘K`, `⇧⌘P`, `⌘O`, `⌃X`, `⌘1`–`⌘9`, `Esc`) that leaves IME marked text and text editing intact (KTD5).
  3. Match the visual hierarchy of the Raycast Clipboard History reference in `ClipboardHistoryView`:
     - Top bar: focused search field (`Type to filter entries...` / «Введите текст для фильтрации…») + `All Types` dropdown on the right + hairline divider.
     - Left column (~38% width): scrollable grouped list with subtle section headers, `36 pt` rows with rounded neutral selection pill, leading `20×20` icon / image thumbnail / color swatch, single-line truncated title, and pin glyph on pinned entries.
     - Right column (~62% width): scrollable rich preview on top (selectable text/monospace preview, strictly local link card built from parsed URL components and system icon — never `LPMetadataProvider`, favicon fetches, or `AsyncImage`, aspect-fit image preview, file card with icon/path/size, large color swatch with HEX/RGB/HSL values) and `Information` metadata table below with alternating rounded striped rows (`Source` with app icon + name, `Type`, type-specific metrics, `Times copied`, `Last copied`).
     - Bottom floating glass pills overlapping a subtle bottom fade mask: left pill with orange clipboard badge + localized app name; right pill with primary action `[↵]` + divider + `Actions` `[⌘][K]`.
  4. Render `ActionsMenuView` anchored cleanly above the bottom-right pill with keyboard navigation, shortcut keycaps, context-sensitive `Open Link` / `Show in Finder` item, destructive styling on Delete/Clear, and Clear History confirmation prompt.
  5. Attach stable `.accessibilityIdentifier` and `.accessibilityLabel` values across search field, filter menu, entry rows, preview, Information fields, primary button, Actions button, and Actions items.
- **Patterns to follow:** Attached Raycast Clipboard History layout reference and `AppTheme` tokens from U3.
- **Test scenarios:**
  - Covers AE3, AE4, AE5, AE8: `HistoryViewModel` filters entries live by text and type, maintains valid selection across filter/delete/pin mutations, computes `Paste to <App>` vs `Copy` label from Accessibility trust + target app name, moves selection up/down across sections (`Pinned` → `Today` → `Yesterday`), handles `⌘1`–`⌘9` index triggers, exposes `Open Link` only for links and `Show in Finder` only for files, routes Paste Without Formatting to plain-text write, deletes selected entry advancing selection cleanly, and preserves pinned items on confirmed Clear History.
  - Edge cases: empty history state, zero search results state, deleting the last entry, toggling Actions menu with `Esc` before dismissing panel.
- **Verification:** `swift build` and `swift test` pass with `HistoryViewModelTests` green.

### U5. AppDelegate Wiring, Menu Bar Status Item, Native Right-Click Menu, and Graceful Shutdown

- **Goal:** Wire all components together in `AppDelegate` and `BuferApp` with `NSStatusItem` left/right click routing, paused icon state, secondary-instance activation, and graceful shutdown persistence.
- **Requirements:** R1, R2, R5, R15, R16, R17, AE7.
- **Dependencies:** U2, U3, U4.
- **Files:**
  - `Sources/Bufer/App/AppDelegate.swift`
  - `Sources/Bufer/App/BuferApp.swift`
  - `Tests/BuferTests/AppDelegateTests.swift`
- **Approach:**
  1. Wire `AppDelegate` following `rusifikator-macos` (`applicationShouldTerminate` returning `.terminateLater`, stopping `ClipboardMonitor` and `HotkeyManager`, flushing pending `HistoryStore` and `BuferConfigStore` writes, then calling `reply(toApplicationShouldTerminate: true)`).
  2. Configure `NSStatusItem` with template clipboard SF Symbol (`clipboard` when active, `clipboard.fill` / `pause.circle` badge or `doc.on.clipboard` vs dimmed/slashed variant when paused, updating live when tracking pauses/resumes).
  3. Route left click to toggle the Settings `NSPopover` (applying the active `AppearanceMode` dynamically instead of hardcoded `.aqua`), and right click / `Control`-click to the native `NSMenu` (`Bufer <version>`, `Open History`, `Pause Tracking` / `Resume Tracking`, `Settings…` `⌘,`, `Clear History…`, `Quit` `⌘Q`).
  4. Bind `SingleInstanceGate.onActivationRequest` to idempotent `showSettings()` (or reopen handler), bind `HotkeyManager` to `ClipboardPanelController.toggle()`, and schedule deferred `SparkleUpdaterService` startup using `AppDelegate.updaterConfigurationStatus(info:)` from `kontext-macos`.
- **Patterns to follow:** `rusifikator-macos/Sources/Rusifikator/App/AppDelegate.swift`, `kontext-macos/Sources/Kontext/App/AppDelegate.swift`.
- **Test scenarios:**
  - `AppDelegateTests` verifies left/right/Control-click action routing, native context menu items and pause/resume label toggling, updater configuration status (`.unconfigured`, `.valid`, `.invalid`), graceful shutdown flushing pending writes before replying to termination, and idempotent activation from a secondary instance.
- **Verification:** `swift build` and `swift test` pass with all unit tests green.

### U6. Packaging, Smoke Tests, Release Scripts, and Release Script Regression Suite

- **Goal:** Implement the complete `kontext-macos`-grade packaging, smoke testing, DMG/appcast/checksum generation, Keychain-timeout guards, and Python regression test suite adapted for single-process `Bufer.app`.
- **Requirements:** R1, R17, R18, R19, AE7.
- **Dependencies:** U5.
- **Files:**
  - `scripts/release-metadata.sh`
  - `scripts/package-app.sh`
  - `scripts/smoke-test-app.sh`
  - `scripts/make-dmg.sh`
  - `scripts/next-version.sh`
  - `scripts/build-release-artifacts.sh`
  - `scripts/verify-release-artifacts.sh`
  - `scripts/release-checks.sh`
  - `scripts/test-release-scripts.py`
- **Approach:**
  1. Adapt `release-metadata.sh` for `Bufer-Info.plist`, `xonika9/bufer-macos`, `Bufer.app`, `Bufer-<version>.dmg`, calendar version validation, and `CHANGELOG.md` release-notes extraction (no extension version parity needed).
  2. Adapt `package-app.sh` from `kontext-macos` for a single executable (no `PlugIns`/`.appex`): validate Sparkle tree, `ditto` Sparkle, enforce `arm64`-only on `Bufer` and all Sparkle Mach-Os via `lipo -thin`, strip Sparkle headers/modules and local symbols (`strip -x`), copy `Info.plist`, `Bufer.icns`, and `ru.lproj`/`en.lproj` (`Localizable.strings` and `InfoPlist.strings`), sign inner-to-outer (`XPCServices/*.xpc`, `Updater.app`, `Autoupdate` with `--options runtime`, then `Sparkle.framework`, then `Bufer.app`, never `--deep`), verify with `codesign --verify --deep --strict`, lint plists, and run `BUFER_SMOKE_STATIC_ONLY=1 scripts/smoke-test-app.sh` before swapping into `dist/Bufer.app` (KTD8).
  3. Adapt `smoke-test-app.sh`: verify `Bufer-Info.plist` keys (`dev.gotacat.Bufer`, `Bufer`, `LSUIElement = true`, `LSMinimumSystemVersion = 26.0`, `Bufer.icns`, HTTPS `SUFeedURL`, 32-byte `SUPublicEDKey`, Sparkle check flags, and `SUEnableSystemProfiling` absent or `false`), exact `Contents/Resources` list (`Bufer.icns`, `en.lproj`, `ru.lproj`), exact two `.strings` files per `.lproj` matching source bytes and expected localized display names (`Буфер` / `Bufer`), absence of private files / headers / SwiftPM `.bundle` dirs, relative symlinks inside bundle, `arm64`-only binaries, and strict codesign. In live launch mode, use an isolated temp `BUFER_DATA_DIR` (refusing installed `/Applications/Bufer.app` unless static-only), verify primary claims the session lock, secondary exits `0` while primary stays alive, and clean up owned processes by start token.
  4. Adapt `make-dmg.sh`, `next-version.sh`, `build-release-artifacts.sh`, `verify-release-artifacts.sh`, and `release-checks.sh`: add a bounded Keychain timeout helper (`BUFER_KEYCHAIN_TIMEOUT_SECONDS`, default 20s) around `generate_appcast` and `sign_update`, add static privacy/zero-network guards in `release-checks.sh` banning `LPMetadataProvider`, `URLSession`, and `AsyncImage` anywhere under `Sources/` (Sparkle handles all updates internally) and banning `print(`, `debugPrint(`, `NSLog(`, `Logger(`, and `os_log(` inside clipboard capture/storage/paste files (`ClipboardMonitor`, `PasteDispatcher`, `HistoryStore`).
  5. Write `scripts/test-release-scripts.py` covering secret/home-path hygiene scanning, version/changelog/tag guards, packaging & static smoke validation (including both `Localizable.strings` and `InfoPlist.strings`, private file rejection, universal binary rejection, symlink escape rejection), live single-instance smoke tests with isolated `BUFER_DATA_DIR`, DMG/appcast/checksum/EdDSA verification, and Keychain timeout regression tests using stub scripts.
- **Execution note:** This unit is packaging and script-guard work; verify via `python3 scripts/test-release-scripts.py`, `scripts/package-app.sh`, and `scripts/smoke-test-app.sh dist/Bufer.app`.
- **Patterns to follow:** `kontext-macos/scripts/*`.
- **Test scenarios:**
  - `test-release-scripts.py` tests hygiene scan (private keys, tokens, local home paths), calendar version & changelog validation, `package-app.sh` / `smoke-test-app.sh` static checks (two `.strings` tables per locale, missing/extra resources, private files, non-arm64 binaries, symlink escapes), live single-instance lock & second-instance exit, `verify-release-artifacts.sh` XML/HTTPS/length/signature/checksum checks, and Keychain timeout failure on stalled `generate_appcast` / `sign_update` stubs.
- **Verification:** `python3 scripts/test-release-scripts.py`, `scripts/package-app.sh`, and `scripts/smoke-test-app.sh dist/Bufer.app` all pass cleanly.

### U7. Public Repository Documentation, Design System, Release Skill, and Community Files

- **Goal:** Complete all public repository docs, design tokens doc, bilingual READMEs, release runbook, private repo release skill, and GitHub templates matching `kontext-macos`.
- **Requirements:** R19.
- **Dependencies:** U6.
- **Files:**
  - `AGENTS.md`
  - `CLAUDE.md`
  - `DESIGN.md`
  - `README.md`
  - `README.en.md`
  - `CHANGELOG.md`
  - `docs/RELEASING.md`
  - `LICENSE`
  - `CONTRIBUTING.md`
  - `SECURITY.md`
  - `CODE_OF_CONDUCT.md`
  - `.github/ISSUE_TEMPLATE/bug_report.yml`
  - `.github/ISSUE_TEMPLATE/feature_request.yml`
  - `.github/ISSUE_TEMPLATE/config.yml`
  - `.github/PULL_REQUEST_TEMPLATE.md`
  - `.claude/skills/release/SKILL.md`
  - `.claude/skills/release/references/checks.md`
  - `.agents/skills/release` (symlink to `../../.claude/skills/release`)
- **Approach:**
  1. Write `AGENTS.md` mirroring `kontext-macos/AGENTS.md` (including the exact `x9-context-files-generator` blocks for execution, sources-of-truth, documentation, and compound-engineering) tailored to single-process `Bufer` contracts and `BUFER_DATA_DIR` / `BUFER_SMOKE_STATIC_ONLY` checks, plus `CLAUDE.md` containing `@AGENTS.md`.
  2. Write `DESIGN.md` documenting Bufer's adaptive Light/Dark native glass clipboard panel and Settings popover design tokens, typography, layout metrics, and interactions.
  3. Write synchronized user-facing `README.md` (Russian) and `README.en.md` (English) explaining installation (including ad-hoc Gatekeeper unblock and optional Accessibility grant for auto-paste), usage (`Option + V`, 5 types, `⌘K` actions, menu-bar popover), privacy guarantees, Sparkle updates, and Developer ID limits — with zero maintainer-only details or local home paths.
  4. Write `CHANGELOG.md` with an initial dated release section `## 26.12.19.1 — 2026-12-19` plus an empty `Unreleased` template matching `release-metadata.sh`'s parser, and `docs/RELEASING.md` adapted for single-process `Bufer`.
  5. Mirror community files (`LICENSE` MIT 2026 `xonika9`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `.github/` templates warning reporters never to attach real clipboard contents or unredacted screenshots) and `.claude/skills/release` + `.agents/skills/release` symlink.
- **Test scenarios:**
  - Test expectation: none -- documentation, templates, and release-skill metadata validated by `scripts/release-checks.sh` (hygiene scanner, changelog/version metadata parser, link check, and bundle private-file exclusion).
- **Verification:** `zsh -c 'source scripts/release-metadata.sh; require_calendar_version; extract_release_notes >/dev/null'` and `scripts/release-checks.sh` pass (or clearly report Keychain timeout if macOS blocks headless Keychain access).

---

## Verification Contract

| Check | Command (run inside `bufer-macos`) | Tier | Covers |
|---|---|---|---|
| Baseline build | `swift build` | blocking | U1–U5 compilation under Swift 6 |
| Unit & parity test suite | `swift test` | blocking | R1–R17, AE1–AE8, localization parity |
| Release script regression tests | `python3 scripts/test-release-scripts.py` | blocking | U6, R18, R19, Keychain timeout guards |
| Metadata & changelog parity | `zsh -c 'source scripts/release-metadata.sh; require_calendar_version; require_strictly_increasing_version; extract_release_notes >/dev/null'` | blocking | U6, U7, R19 |
| App bundle packaging | `scripts/package-app.sh` | blocking | U6, R18, arm64-only, Sparkle thinning, signing |
| Static & live smoke test | `scripts/smoke-test-app.sh dist/Bufer.app` | blocking | U6, R1, R17, R18, AE7 |
| Full release gate | `scripts/release-checks.sh` | blocking (Keychain signing step degrades to documented blocker only if headless Keychain prompts) | R18, R19, repo hygiene |
| Live E2E GUI test (`cua-driver`) | Launch packaged `dist/Bufer.app` with isolated `BUFER_DATA_DIR` (direct executable or `open --env`, immediately deleted after test) + synthetic test data (all 5 types + concealed negative check) + temporary TextEdit window | blocking (up to 3 fix cycles; macOS TCC/hotkey conflicts documented if blocked) | R2–R16, F1–F4, AE1–AE8, Raycast visual fidelity |

---

## Definition of Done

- All implementation units `U1`–`U7` are implemented and landed as separate atomic local commits on `main` in `bufer-macos`, with no remote configured, no push, and no PR.
- Every blocking check in the Verification Contract passes on a clean tree (`git status --short` empty), or any macOS Keychain interactive-dialog blocker in `build-release-artifacts.sh` is explicitly isolated and evidenced without hanging.
- Stage simplification (`ce-simplify-code`) and independent code review (`ce-code-review`) have completed on the implementation, with eligible mechanical fixes applied, re-verified, and committed, and any residual findings recorded in the final report.
- End-to-end GUI verification via `cua-driver` has run against packaged `dist/Bufer.app` using synthetic test data (all 5 types + concealed-type negative check), verified layout against the Raycast Clipboard History reference via screenshots, tested search, type filtering, previews, `Information`, `⌘K` actions, Settings popover, right-click menu, and TextEdit round-trip, and cleaned up all temporary windows, synthetic artifacts, and the `cua-driver` session.
- No abandoned experimental code, stray scratch files, local home paths, or user clipboard data remain anywhere in the repository, screenshots, logs, or final report.
