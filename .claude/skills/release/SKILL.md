---
name: release
description: Use for this repository when the owner asks to prepare or publish a version of Bufer — «подготовь релиз», «сделай релиз», «выпусти релиз», "prepare a release", "publish the release". Do not use for an ordinary changelog edit, commit, push, build, packaging run, or check that is not explicitly a release.
metadata:
  internal: true
---

# Release

Prepare or publish a version of Bufer from the complete repository state. The latest public tag, the full diff to the release candidate, `CHANGELOG.md`, `Bufer-Info.plist`, the release scripts and the update channel are the sources of truth; never infer release scope from the current conversation or the newest commits alone.

This is a private repository-local skill for Claude Code and Codex. Its canonical source is `.claude/skills/release`; `.agents/skills/release` exposes that source through a repository-relative symlink. It must never reach the application bundle or the published artifacts.

## Select the mode

- **Prepare** — the request is to prepare a release. Determine the calendar version, update the release files, run the release gate. Stop before commit, push, tag and publication.
- **Publish** — the owner explicitly asks to make or ship the release. Everything preparation does, plus a release commit, a push to `main`, the GitHub Release, and verification that an installed previous version can see the update.

A request to commit, push, edit `CHANGELOG.md`, build, package or run checks is not release authority. «Сделай релиз» grants publication authority, including the computed version.

## Establish the candidate

Resolve the repository root from this skill's location, then read:

- the worktree, the current branch, the remotes and the latest `v*` tag;
- the complete commit range and diff from that tag to the candidate, including uncommitted and untracked files;
- `README.md`, `README.en.md`, `DESIGN.md`, `docs/RELEASING.md`, `CONTRIBUTING.md`, `CHANGELOG.md`;
- `Sources/Bufer/Resources/Bufer-Info.plist` — `CFBundleShortVersionString`, `CFBundleVersion`, `SUFeedURL`, `SUPublicEDKey`, and the update settings (`SUEnableAutomaticChecks`, `SUAutomaticallyUpdate`, `SUScheduledCheckInterval`);
- `scripts/release-metadata.sh`, `scripts/release-checks.sh`, `scripts/build-release-artifacts.sh`, `scripts/verify-release-artifacts.sh`, `scripts/package-app.sh`, `scripts/smoke-test-app.sh`.

Preserve unrelated and owner-authored changes. When the candidate cannot be separated from unrelated work, when the branch cannot safely produce the intended `main` release, or when the remote conflicts with local history, stop and name the exact blocker instead of rewriting history, discarding files, merging or force-pushing.

Reconcile every user-visible change since the latest public tag with the release notes, reading the semantic diff rather than trusting commit subjects.

## Prevent documentation drift

Follow the source ownership defined in the repository instructions. Trace every changed behaviour, command, address and claim in the candidate to its owning section. A changed public contract needs an accurate section or an evidence-backed determination that it has no documentation impact; the absence of a documentation file from the diff is not that evidence.

Correct the repository contracts when the candidate changes what they describe. In particular, keep `README.md` and `README.en.md` in step on the six entry types, the `Option + V` panel and keyboard flow, the `⌘K` actions, pinning and Clear History, Settings, privacy filtering, link previews and local storage, the optional Accessibility permission and copy-only fallback, updates, and the limits of a build without Developer ID. Update `DESIGN.md` when color tokens, typography, layout metrics or interaction behavior change, and `docs/RELEASING.md` when the release process changes.

Load the installed `humanizer-ru` skill for the final Russian prose and apply its documentation-level rules without changing facts, commands, identifiers, links or supported-behaviour claims. Resolve the skill from the live runtime rather than a personal absolute path.

## Determine the version

Both version fields hold the same calendar version `YY.M.D.N` defined in `docs/RELEASING.md`: `CFBundleShortVersionString` and `CFBundleVersion` in `Sources/Bufer/Resources/Bufer-Info.plist`. After fetching the public tags, `scripts/next-version.sh` prints the next one. Announce it and continue within the requested mode without a separate confirmation.

A version the owner names takes precedence when it has a valid date, is newer than the latest public release and has no public tag or release; otherwise report the conflict and ask only about that. When midnight in Moscow passes before the release commit, recompute a computed version and align the changelog date.

## Prepare the release files

With the selected version:

- set it in both `CFBundleShortVersionString` and `CFBundleVersion` of `Sources/Bufer/Resources/Bufer-Info.plist` — both fields must be identical and increase;
- move the populated `Unreleased` content into `## YY.M.D.N — YYYY-MM-DD` with the same date;
- leave an empty `Unreleased` template with `Главное`, `Установка и обновление`, `Совместимость` and `Несовместимые изменения`;
- write the notes from the owner's point of view, covering the whole candidate, and state `Нет.` explicitly when there are no incompatible changes;
- apply the identified documentation corrections.

Never introduce private paths, credentials, tokens, API keys, real clipboard contents, real file contents or fabricated evidence, and never include changes outside the candidate.

## Release gate

Run the complete command set in [checks.md](references/checks.md). A failed command blocks preparation and publication until it is fixed or the owner explicitly changes scope. A partial gate is never presented as a successful release. A `BUFER_KEYCHAIN_TIMEOUT_SECONDS` timeout is a blocker; answer the Keychain dialog or raise the timeout, never skip signing.

Preparation is complete when both version fields hold the selected version, `CHANGELOG.md` carries that version with its date and a reset `Unreleased`, the notes cover the tag-to-candidate diff, the documentation matches the candidate, every check passes, and `dist/release` holds a disk image, a signed `appcast.xml`, checksums and release notes for that version.

## Publish

Publication needs every preparation condition plus explicit publication authority.

Commit the coherent release candidate without absorbing unrelated changes, push it to `main` without force, then create a draft release for `v<version>` from that commit. Attach the disk image, `appcast.xml` and `SHA256SUMS` from `scripts/build-release-artifacts.sh`. Verify the complete attachment set before publishing the draft: an incomplete release must never become the latest release and replace the working update feed. If an upload fails, leave the release as a draft and report the blocker. The repository has no release automation, so this skill creates the tag and the GitHub Release itself; if automation is ever added, let it own them and do not create them in parallel.

Name the release `Bufer <version>` — `Bufer 26.12.19.1`. The release list is a public shelf read top to bottom, so the title carries the product name and the version, never the tag or a bare number. `scripts/build-release-artifacts.sh` already writes that heading into the Sparkle release notes embedded in `appcast.xml` and `scripts/make-dmg.sh` into the volume name; read the title from them and from the previous releases instead of inventing one. Verify the published list afterwards: a title that breaks the row of its neighbours is a defect, and it is corrected in place — the title is metadata, not a released artifact.

`appcast.xml` must be attached to every release. The update feed resolves to the newest release, so a release published without it breaks updating for every installed copy.

## Safety

Never force-push, delete or move a published tag, overwrite an existing release, absorb unrelated changes, publish while a required check fails, commit keys or tokens, hide the limits of a build without Developer ID, replace inner-to-outer signing with `--deep`, replace the pinned `Bufer Release` certificate, or buy a certificate or touch the Apple account.

The private EdDSA key and the `Bufer Release` private key stay in the Keychain. They never appear in the repository, the artifacts, the logs or the report. Never weaken the static network-boundary and zero-clipboard-logging guards to make the gate pass.

When the branch, the remote, the signing key, the checks or the publication route make a safe continuation impossible, stop and name the concrete blocker. A partially completed cycle is `BLOCKED`, never a release.

## Done

Publication is complete only when all of the following hold, each read from the real artifact rather than from a report:

- the GitHub Release for `v<version>` exists and its tag points at the release commit;
- its title reads `Bufer <version>` and stands in one row with the previous releases;
- the disk image downloads and its checksum matches `SHA256SUMS`;
- `appcast.xml` is reachable at the feed address in `SUFeedURL` and names the released version;
- download the three published attachments into a separate temporary directory and run `scripts/verify-release-artifacts.sh <download-directory>` successfully against those files; a pass against local `dist/release` is not publication evidence;
- the single `Bufer.app` in the disk image reports the same version in both plist fields, every binary is `arm64` only, Sparkle helpers keep hardened runtime, `require_release_signature` from `scripts/release-metadata.sh` passes for it, and the bundle contains no private tooling or Finder extension;
- an installed previous version reports the new version through «Проверить обновления» in Settings;
- every required check passed.

The final report states the version, the commit, the tag, the release link, the published artifacts, the check results, the state of the update channel, and the remaining limits — including that the build has no Developer ID and no notarisation.
