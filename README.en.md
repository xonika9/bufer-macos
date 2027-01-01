<p align="center">
  <img src="assets/bufer-hero.jpg" alt="Bufer: the whole clipboard history at hand" width="100%">
</p>

<p align="center">
  Language: <a href="README.md">Русский</a> · <strong>English</strong>
</p>

# Bufer

[![Latest release](https://img.shields.io/github/v/release/xonika9/bufer-macos?label=release)](https://github.com/xonika9/bufer-macos/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/xonika9/bufer-macos/total?label=downloads)](https://github.com/xonika9/bufer-macos/releases)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple&logoColor=white)](#installation)
[![MIT license](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Clipboard history in the macOS menu bar: a native glass panel with instant search, previews and actions that keeps what you copy on your Mac only.

- Six entry types: text (including formatted text), links, emails, images, files and colors (`hex`, `rgb`, `hsl`, `oklch`). Each type has its own preview and `Information` table.
- By default `⌥V` (`Option + V`) opens and closes the floating history panel. Search is focused immediately, with a type filter (`⌘P`), date grouping and a pinned section.
- `⌘K` opens a searchable actions menu: paste, paste and keep window open (`⌥↵`), paste without formatting or as PNG (`⇧↵`), copy (including `HEX`/`RGB`/`HSL`/`OKLCH`), Share…, extract text (`⌥⌘C`) or QR codes (`⌥⇧⌘C`) from images offline via Apple Vision, save images (`⌘S`), annotate in Preview (`⇧⌘A`), Quick Look (`⌘Y`), edit content (`⌘E`), rename (`⇧⌘R`), pin (`⇧⌘P`), open links, compose email or reveal files in Finder (`⌘O`), delete entries (`⌃X`), delete recent entries (`⇧⌘X`) and clear history (`⌃⇧X`). The bottom-left `Bufer` pill opens Settings (`⌘,`).
- Clicking the menu-bar icon opens and closes the clipboard history panel; right-clicking opens a quick menu (pause tracking, settings, clear history, quit). Settings open inside the main window via the bottom-left `Bufer` pill or `⌘,`.
- The interface follows the system Light or Dark appearance (or the one chosen in Settings), and strings are localized into Russian and English.
- Updates arrive through [Sparkle](https://sparkle-project.org) over HTTPS with EdDSA signature verification.

> I publish field notes on AI models and developer tooling in [Контролируемые галлюцинации](https://t.me/+DOZWlhI4r4EyYjgy), a Russian-language Telegram channel.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/bufer-history-dark.png">
    <img src="assets/bufer-history-light.png" alt="The history panel: entries on the left, preview and information on the right" width="640">
  </picture>
</p>

<p align="center">
  <sub>On the left, everything you copied. On the right, what is about to be pasted.</sub>
</p>

## Installation

Requires macOS 26 or newer on Apple Silicon.

1. Download `Bufer-<version>.dmg` from the [latest release](https://github.com/xonika9/bufer-macos/releases/latest).
2. Open the disk image and drag Bufer into Applications.
3. Launch Bufer from Applications. macOS will refuse the first launch — that is expected, see below.

The application is signed with the project's own certificate and no Apple Developer ID certificate, so the first launch is unblocked by hand, once:

1. try to open Bufer from Applications;
2. open System Settings → Privacy & Security;
3. under Security, click "Open Anyway" and confirm with your password.

After that it opens on a double click like anything else. The limits of this arrangement are described under [Signing and Gatekeeper](#signing-and-gatekeeper).

Accessibility permission is needed only for automatic pasting. Without it Bufer still works: `↵` copies the selected entry to the clipboard, closes the panel and returns focus to the previous application, and you paste it yourself. If you want `↵` to paste right away, grant access in System Settings → Privacy & Security → Accessibility. The status and an "Open System Settings" button are in Settings. The application shows no permission prompts at launch.

Keep Bufer in Applications: updates cannot be installed from a mounted disk image or a quarantined copy, and "Launch at Login" only works for a copy in Applications.

Accessibility access survives updates. The exception is updating from version `26.12.23.1` or earlier: those carried a different signature, so access has to be granted once more. If `↵` only copies the entry after such an update, remove Bufer from System Settings → Privacy & Security → Accessibility and add it again. Settings and history are preserved.

## Usage

The Bufer icon appears in the menu bar. Left-clicking toggles the clipboard history panel; right-clicking (or Control-clicking) opens a short context menu with the version, "Open History", "Pause Tracking" or "Resume Tracking", "Clear History…", "Settings…" (`⌘,`) and "Quit" (`⌘Q`). While tracking is paused, the icon dims and changes to a pause symbol. If macOS denies clipboard reads or asks for permission every time, the icon changes to a warning triangle and its tooltip tells you to allow access in System Settings.

### Clipboard History

Press `⌥V` (`Option + V`) to open the floating panel. Search is focused immediately and the first entry is selected. You can drag the panel anywhere on screen and its position is remembered between openings; you can re-center it on the active screen by double-clicking the header or clicking **Center** in Settings under **System**. The panel closes on `Esc`, `⌘W`, on a click outside it, or after an action completes.

- **Search and filter.** Typing in the search field filters entries immediately by text, link, email, page title, file name, image dimensions (including `1920x1080`) and custom entry name. To the right of the search field is the type menu (`⌘P`): "All Types", "Text", "Links", "Emails", "Images", "Files", "Colors". When nothing matches, a one-click reset button clears the search and filter.
- **List.** On the left entries are grouped into sections: pinned entries at the top, then "Today", "Yesterday" and dates. Each entry has an icon (or site favicon for links when previews are enabled) or thumbnail, a one-line summary and a pin symbol when pinned.
- **Preview and Information.** On the right the selected entry shows its content: prose or a monospaced code card, website preview (`og:image` and title), email address, frameless image on glass, file with its path (plus inline previews for text, source-code and single image files) or color with `HEX`, `RGB`, `HSL` and `OKLCH` formats (with a checkerboard behind translucent swatches). Below the preview is the Information table: source, type, `URL` and `Title` for links, dimensions or character and word counts, times copied, last copied time.
- **Re-copying and pasting.** Copying identical content again does not create a duplicate: the entry moves to the top, its copy count increases and its last-copied time updates. Pasting or copying an entry from the history panel does the same, keeping the most recently used entry at the top of the list.

Entry types:

- **Text** — plain and formatted. Formatting is preserved for pasting, and the preview shows a "Formatted text" badge when present.
- **Link** — web addresses and URIs with open support. For public web links Bufer can fetch the preview image (`og:image`), page title and site icon with local caching (toggleable in Settings).
- **Email** — email addresses and `mailto:` links with quick compose (`⌘O`).
- **Image** — raster images up to 25 MB; a thumbnail is generated for the list. Supports offline OCR text (`⌥⌘C`) and QR-code (`⌥⇧⌘C`) extraction via Apple Vision (recording extracted text into history when tracking is active), saving as PNG (`⌘S`), annotating in Preview (`⇧⌘A`), pasting as PNG (`⇧↵`) and Quick Look (`⌘Y`). Images larger than 25 MB are skipped whole.
- **File** — one or more files from Finder with system icons, paths and inline previews for text, source-code and single image files. If a file is no longer available, the panel warns you.
- **Color** — strings such as `#RRGGBB`, `rgb(...)`, `hsl(...)` and `oklch(...)` (including CSS Color 4 slash-alpha syntax) with a color swatch, format breakdown and direct `HEX`/`RGB`/`HSL`/`OKLCH` copy actions.

Keys in the panel:

- `↑` / `↓` (plus `⌃N` / `⌃P`, `Page Up` / `Page Down`, `⌘↑` / `⌘↓`) — move through the entry list;
- `↵` — perform the primary action: paste into the active application (or copy when Accessibility is not granted or there is no active target window);
- `⇧↵` — paste without formatting (for text, links, emails, colors and file paths) or paste as PNG (for images);
- `⌥↵` — paste and keep the window open;
- `⌘C` or `⌘↵` — copy the selection without pasting;
- `⌥⌘C` — extract and copy text from an image (OCR);
- `⌥⇧⌘C` — extract and copy text from a QR code in an image;
- `⌘P` — open the type filter menu;
- `⌘Y` — Quick Look the selected entry (`Space` or `Esc` closes it);
- `⌘E` — edit text, link, email or color content (with Undo `⌘Z` and Redo `⇧⌘Z`);
- `⇧⌘R` — rename the entry (`↵` or `⌘↵` confirms);
- `⌘S` — save an image as PNG;
- `⇧⌘A` — open an image in Preview to annotate;
- `⇧⌘P` — pin or unpin the entry;
- `⌘O` — open the link, compose email or show the file in Finder;
- `⌃X` — delete the entry;
- `⇧⌘X` — delete recent unpinned entries (last 5 minutes, 15 minutes, 1 hour or 24 hours);
- `⌃⇧X` — clear history (with confirmation);
- `⌘1`–`⌘9` — perform the primary action for the entry at that position in the list;
- `⌘K` — open the actions menu;
- `⌘,` — open Settings (same as clicking the bottom-left `Bufer` pill);
- `⌘W` — close the panel;
- `Esc` — clear the actions menu search, dismiss an overlay, clear the history search, reset the active type filter, or close the panel.

The actions menu (`⌘K`) groups commands for the selected entry: paste (including "Paste and Keep Window Open", plain text, file paths or PNG; when Accessibility is not granted or there is no target app, labels switch cleanly to Copy mode without a duplicate Copy row), copy (including `HEX`/`RGB`/`HSL`/`OKLCH` color formats and image OCR/QR), the system "Share…" sheet, saving or annotating images in Preview, Quick Look, editing, renaming, pinning, opening links/email/Finder, deleting the entry, "Delete Recent Entries…" and "Clear History". A built-in search bar at the bottom filters actions immediately using both localized titles and English keywords (such as `ocr`, `qr`, `pin`); arrow keys move through the list and `↵` runs the item. Clearing history and deleting recent entries remove only unpinned entries together with their attachments; pinned entries stay. Clear History is also available from the menu-bar menu and Settings.

### Settings

Settings open directly inside the main window when you click the bottom-left `Bufer` pill, press `⌘,`, or choose "Settings…" from the menu-bar context menu. All sections appear in a single scrollable list on the right while the left sidebar highlights the active section and jumps to any section you click. Click "History" or press `Esc` to return to clipboard history; clicking outside dismisses the panel just like in history mode:

- **System** — pause tracking switch, theme ("System", "Light" or "Dark"), panel position with a "Center" button, "Fetch Link Previews", and "Launch at Login". If macOS requires approval for login launch, a button to open System Settings appears next to it.
- **Global Shortcut** — record a new shortcut (requires at least one of `⌘`, `⌃`, `⌥`), reset to `⌥V`, see messages when another application holds the shortcut or macOS disallows it, and check Accessibility status with an "Open System Settings" button.
- **Storage** — history limit (100, 200, 500 or 1000 entries; 500 by default), retention period (7, 30, 90 days or Forever; 30 days by default) and a "Clear History…" button with confirmation. Pinned entries are never removed by limits or clearing; images are saved up to 25 MB.
- **Excluded Applications** — applications whose copies never enter history. Add an application from Applications, remove any entry or reset the list to the default set.
- **Updates** — the "Check for Updates" button and the state of the check.
- The section header includes a status refresh button; the bottom of the sidebar shows the version and "Quit".

If macOS restricts clipboard access and requires confirmation or denies reading, Settings display a warning banner with the current state and a button to open access settings. If `config.json` is damaged, Settings show a banner with a one-click "Restore Defaults" action; history storage errors show a separate banner and mark the Storage section.

Two habits worth knowing in advance:

- **One instance per session.** A second launch opens the running copy's window and exits immediately — no second menu bar icon appears.
- **Changes apply immediately.** Settings save automatically, the shortcut re-registers without a restart, and the open panel and following openings use the new theme and limits.

## Updates

The "Check for Updates" button lives in Settings, in the Updates section; next to it you can see whether a check is running, the latest version is installed, a new version is available or the check failed. Just after launch, update preparation may appear briefly; checking is unavailable until it finishes. Once a day the application quietly checks the channel on its own and never interrupts your work; the update window only opens on an explicit click.

Updates run on [Sparkle](https://sparkle-project.org), the standard update mechanism for macOS applications distributed outside the App Store:

- metadata and the image are fetched over HTTPS only;
- the image is verified by an EdDSA signature before it is unpacked, and a modified file is not installed;
- the owner confirms the installation, after which the application relaunches;
- quarantine is cleared from a verified update, so the unblocking step from Installation is not repeated.

Updating is refused while the application runs from a mounted disk image or a quarantined copy: move it to Applications first. The application says so explicitly in that case.

## Privacy

- Everything stays local by default: there is no telemetry, analytics, account, advertising or cloud sync. OCR text and QR-code extraction from images run completely offline via Apple Vision.
- The network is used only for optional Sparkle update checks over HTTPS and (when "Fetch Link Previews" is enabled) for loading the page title, `og:image` and site icon of public web links. Link preview requests use an ephemeral cookie-free session without credentials, skip `localhost`, private and non-public IPs (including after DNS resolution, on redirects and by actual remote connection address, allowing only global unicast IPv6 `2000::/3`), block HTTPS-to-HTTP downgrades, skip URLs carrying sensitive query parameters like tokens or keys, cap source image dimensions before decoding, and cache normalized thumbnails locally in `blobs/`. Turning the switch off in Settings stops all link preview requests.
- **Sensitive data stays out of history.** The application ignores pasteboard items marked as concealed, transient or auto-generated (`org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType` and legacy password-manager markers) and copies from excluded applications. By default Apple Passwords, Keychain Access, 1Password, 1Password 7, Bitwarden, KeePassXC, Proton Pass, Enpass, Dashlane and LastPass are excluded; the list can be changed in Settings. The source of a copy is determined by both the frontmost application at copy time and `org.nspasteboard.source` when provided (covering menu-bar password managers); if an application neither marks its data as confidential nor reports its source, exclude it manually.
- History and settings live in `~/Library/Application Support/Bufer/` (`0700` directory): `config.json`, `history.json` and the `blobs/` folder for images and formatted text, created atomically with `fsync` and `0600` permissions. The single-instance lock file `dev.gotacat.Bufer.instance.lock` (`0600`) lives there too. Temporary copies opened in Preview (`$TMPDIR/bufer-preview/`) are cleaned up automatically after 24 hours and on Clear History. If `config.json` or `history.json` is corrupted, Bufer preserves a backup beside it (`config.corrupt-*.json` or `history.corrupt-*.json`) instead of silently overwriting it; a degraded config load keeps tracking paused and link previews off until settings are saved or restored. When `history.json` reaches the 64 MB manifest cap, the oldest unpinned entries are evicted automatically while pinned entries stay. Copied content, file paths and metadata are readable only by your account; enable FileVault to encrypt the disk.
- The application never writes clipboard contents, paths or file names to logs, diagnostics, error text or the update channel.
- If you enable "Launch at Login" for a copy in Applications and macOS's standard mechanism does not find the application, Bufer creates `~/Library/LaunchAgents/dev.gotacat.Bufer.plist` (`0600` permissions) and removes it when you turn "Launch at Login" off.
- If macOS restricts clipboard access, Bufer does not bypass the restriction and reports the access state in Settings. Accessibility permission is needed only for automatic pasting with `⌘V`; without it the application only copies the selection to the clipboard.

## Signing and Gatekeeper

The project has no Apple Developer ID certificate and no notarization. What follows from that:

| | Current state |
| --- | --- |
| First launch | Gatekeeper does not trust the project's own certificate; unblocked by hand, once |
| Updates | Verified by EdDSA; quarantine is cleared, so no repeat unblocking |
| What replaces Developer ID | The application trusts only images signed with the owner's private key |
| macOS protections | Nothing is disabled: Gatekeeper, quarantine and signature checks work normally |
| Architecture | Built for Apple Silicon and marked `arm64`; Intel Macs will not receive updates |
| Signing key | Without Developer ID, `SUPublicEDKey` cannot be rotated through an update |

Obtaining a certificate later breaks nothing for installed copies; what changes then is described in [docs/RELEASING.md](docs/RELEASING.md).

## Building from source

The project deliberately stays a compact Swift Package.

```sh
swift build
swift test
scripts/package-app.sh
scripts/smoke-test-app.sh dist/Bufer.app
```

The bundle lands in `dist/Bufer.app`. The full smoke test launches the packaged copy with an isolated temporary `BUFER_DATA_DIR` without disturbing an installed Bufer. Environment details, working in Xcode and the rules for changes are in [CONTRIBUTING.md](CONTRIBUTING.md); the release process is in [docs/RELEASING.md](docs/RELEASING.md).

## Contributing and security

Bug reports, reproducible compatibility findings and focused improvements are welcome — start with [CONTRIBUTING.md](CONTRIBUTING.md). Never attach real clipboard contents, passwords, secrets or unredacted screenshots of clipboard history to public issues, pull requests or screenshots. Report vulnerabilities through [SECURITY.md](SECURITY.md) rather than a public issue. Conduct is covered by the [Code of Conduct](CODE_OF_CONDUCT.md).

Version history lives in [CHANGELOG.md](CHANGELOG.md).

## Related apps

This app has siblings with the same look and habits:

- [Kontext](https://github.com/xonika9/kontext-macos): paths, VS Code and new files right in the Finder menu.
- [Rusifikator](https://github.com/xonika9/rusifikator-macos): turns a voice transcript into clean Russian prose.

## License

[MIT](LICENSE).
