# Security Policy

## Reporting a vulnerability

Do not open a public issue for vulnerabilities, leaked credentials, or reports
that contain private data, real clipboard contents, real file names or paths,
or unredacted clipboard screenshots.

Use [GitHub private vulnerability reporting](https://github.com/xonika9/bufer-macos/security/advisories/new).
Include:

- the affected area — clipboard capture and privacy filtering, local storage
  and permissions, the paste dispatcher and synthetic paste, the Clipboard
  History panel or Settings, the update channel, packaging and signing,
  or the single-instance claim;
- the application version (`CFBundleVersion`) and your macOS version;
- the smallest reproducible example using synthetic data;
- realistic impact and the preconditions it needs;
- a suggested fix, if you have one.

Strip real clipboard contents, passwords, secrets, personal file names and
paths, and unrelated personal data from the report before sending it. The
project aims to acknowledge a report within seven days; a fix or disclosure
timeline depends on severity, reproducibility, and whether Sparkle or macOS
itself is involved.

## Supported versions

Security fixes target the latest published release. Older versions may get
guidance, but are not maintained as separate branches. Because a published
version is immutable, a fix always ships as a new version.

## Scope

In scope: pasteboard monitoring and privacy filtering (concealed, transient,
auto-generated and password-manager markers, excluded applications, macOS
pasteboard access behavior), pasteboard writes and the synthetic `⌘V` paste
path and Accessibility gating, plain-text paste handling, local storage
permissions, symlink and ownership checks, atomic writes, retention and orphan
blob cleanup, link preview SSRF/privacy guards, log and error content, the update channel
and its EdDSA signature verification, the packaging scripts, and the
single-instance `flock` claim.

Out of scope, though still worth telling us about:

- vulnerabilities in Sparkle or macOS — report those to their maintainers as
  well;
- the absence of an Apple Developer ID certificate and notarization. This is a
  documented, deliberate limitation described in the README, not a defect. No
  macOS protection is disabled by it;
- other applications or processes with the same user account or Full Disk Access
  reading the user's local support files.

## What the project promises

- Clipboard history stays local: there is no telemetry, analytics, account, or
  sync. Network requests are strictly limited to optional Sparkle update checks
  over HTTPS and optional website link previews (`og:image`, title, `favicon`)
  in `LinkMetadataFetcher` (toggleable in Settings).
- Link preview fetching uses an ephemeral cookie-free session, blocks non-HTTP(S)
  schemes, embedded credentials, `localhost`/private/link-local/reserved IPs
  (including after DNS resolution and across redirects), HTTPS-to-HTTP
  downgrades, and URLs carrying sensitive query parameter names, and normalizes
  downloaded images into bounded local PNG blobs.
- OCR and QR extraction run strictly offline via Apple Vision.
- Clipboard contents, file paths and configuration never reach logs,
  diagnostics, error messages or the update channel.
- Pasteboard reads respect macOS access behavior, skip privacy-marked pasteboard
  types and excluded applications before reading payload data, and Bufer's own
  pasteboard writes never re-enter history.
- `Bufer` posts a synthetic `⌘V` only when Accessibility trust is granted
  (checked live via `AXIsProcessTrustedWithOptions` without gating on
  `CGPreflightPostEventAccess()`); without permission the primary action is
  copy-only and no startup permission prompt is shown.
- Local history, configuration, blobs and the instance lock stay in a `0700`
  directory with atomic `0600` files, validated ownership and symlink checks,
  bounded payload sizes, and orphan blob removal.
- Update metadata and artifacts are fetched over HTTPS and verified by an
  EdDSA signature before installation.
- The private signing key exists only in the maintainer's Keychain — never in
  the repository, the artifacts, the logs, or the shipped application.

A report showing that one of these does not hold is exactly the report this
project wants.
