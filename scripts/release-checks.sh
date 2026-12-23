#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

step() {
  print "\n=== $1 ==="
}

step "no secrets in the working tree"
# git grep uses POSIX regular expressions, so no \b here: the pattern would be
# rejected and a rejected pattern finds nothing, which reads exactly like a
# clean tree. --untracked covers new non-ignored files before they are added.
set +e
secret_hits=$(git -C "$release_repo_root" grep -lIE --untracked \
  -e '-----BEGIN [A-Z0-9 ]*PRIVATE KEY' \
  -e '(^|[^A-Za-z0-9_-])sk-[A-Za-z0-9_-]{16,}' \
  -e 'gh[pousr]_[A-Za-z0-9_-]{20,}' \
  -e 'github_pat_[A-Za-z0-9_-]{20,}' \
  -e '(^|[^A-Za-z0-9])(AKIA|ASIA)[0-9A-Z]{16}([^A-Za-z0-9]|$)' \
  -e '(^|[^A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}' \
  -e '(^|[^A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}([^A-Za-z0-9_-]|$)' \
  -- . 2>/dev/null)
secret_status=$?
set -e
(( secret_status <= 1 )) || {
  print -u2 "The secret scan could not run (exit $secret_status)."
  exit 1
}
[[ -z "$secret_hits" ]] || {
  print -u2 "The working tree contains something that looks like a secret:"
  print -u2 "$secret_hits"
  exit 1
}

command -v python3 >/dev/null 2>&1 || {
  print -u2 "The repository hygiene scanner is missing: python3"
  exit 1
}
set +e
hygiene_hits=$(python3 - "$release_repo_root" "$public_ed_key" <<'PY'
import base64
import binascii
import hashlib
from pathlib import Path
import re
import subprocess
import sys

repo_root = Path(sys.argv[1])
canonical_public_key = sys.argv[2]

ALLOWED_TEST_PUBLIC_KEY_SHA256 = {
    "scripts/test-release-scripts.py": {
        "23ac2a78d1b81bd17e170abb39d27f2f48ca77852103bc0ae455c068a528e05a",
        "c86d576737a9f34fe146e2ccd0e9faa515f244357804f7976169c9dbb783c4eb",
    },
}
ALLOWED_HOME_PLACEHOLDERS = {"example", "user", "username", "shared"}

BASE64_KEY_RE = re.compile(
    r"(?<![A-Za-z0-9+/])([A-Za-z0-9+/]{43}=|[A-Za-z0-9+/]{128})(?![A-Za-z0-9+/=])"
)
LOCAL_HOME_PATH_RE = re.compile(r"(?<![A-Za-z0-9_.-])/Users/([A-Za-z0-9._-]+)/")


def decode_base64(token):
    try:
        return base64.b64decode(token, validate=True)
    except (binascii.Error, ValueError):
        return None


canonical_public_key_bytes = decode_base64(canonical_public_key)

listed = subprocess.run(
    ["git", "-C", str(repo_root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
    capture_output=True,
)
if listed.returncode != 0:
    sys.exit(2)

findings = []
for raw_rel in listed.stdout.split(b"\0"):
    if not raw_rel:
        continue
    rel_path = raw_rel.decode("utf-8", errors="surrogateescape")
    full_path = repo_root / rel_path
    if full_path.is_symlink() or not full_path.is_file():
        continue
    data = full_path.read_bytes()
    if b"\x00" in data[:8192]:
        continue
    text = data.decode("utf-8", errors="replace")
    allowed_for_file = ALLOWED_TEST_PUBLIC_KEY_SHA256.get(rel_path, set())

    for lineno, line in enumerate(text.splitlines(), 1):
        key_flagged = False
        for match in BASE64_KEY_RE.finditer(line):
            token = match.group(1)
            if token == canonical_public_key:
                continue
            if allowed_for_file and hashlib.sha256(token.encode("ascii")).hexdigest() in allowed_for_file:
                continue
            if len(token) == 128 and token.isalpha() and not token.isupper():
                continue
            decoded = decode_base64(token)
            if decoded is None or len(decoded) not in (32, 96):
                continue
            if canonical_public_key_bytes is not None and decoded == canonical_public_key_bytes:
                continue
            key_flagged = True
            break
        if key_flagged:
            findings.append(f"{rel_path}:{lineno}: private-key-export")

        path_flagged = False
        for match in LOCAL_HOME_PATH_RE.finditer(line):
            username = match.group(1)
            if username.lower() in ALLOWED_HOME_PLACEHOLDERS:
                continue
            path_flagged = True
            break
        if path_flagged:
            findings.append(f"{rel_path}:{lineno}: local-home-path")

if findings:
    print("\n".join(findings))
    sys.exit(1)
PY
)
hygiene_status=$?
set -e
if (( hygiene_status == 2 )); then
  print -u2 "The repository hygiene scan could not run."
  exit 1
elif (( hygiene_status != 0 )); then
  print -u2 "The working tree contains disallowed private-key exports or local home paths:"
  print -u2 "$hygiene_hits"
  exit 1
fi
print "no key, token, or local path patterns found"

step "network boundary and zero-clipboard-logging guard"
python3 - "$release_repo_root" <<'PY'
from pathlib import Path
import re
import sys

repo_root = Path(sys.argv[1])
sources_root = repo_root / "Sources"


def reject(message):
    print(message, file=sys.stderr)
    sys.exit(1)


if sources_root.is_symlink() or not sources_root.is_dir():
    reject("Sources directory is missing or not a directory: Sources")

strict_network_pattern = re.compile(
    r"LPMetadataProvider|AsyncImage|NWConnection|NWBrowser|WKWebView|NSURLConnection"
)
url_session_pattern = re.compile(r"URLSession")
allowed_url_session_files = {
    "Sources/Bufer/System/LinkMetadataFetcher.swift",
}
for path in sorted(sources_root.rglob("*")):
    if not path.is_file() or path.is_symlink():
        continue
    rel = path.relative_to(repo_root).as_posix()
    try:
        data = path.read_bytes()
    except OSError as error:
        reject(f"Could not read source file {rel}: {error}")
    if b"\x00" in data[:8192]:
        continue
    text = data.decode("utf-8", errors="replace")
    for lineno, line in enumerate(text.splitlines(), 1):
        match = strict_network_pattern.search(line)
        if match:
            reject(f"Forbidden network API '{match.group(0)}' in {rel}:{lineno}")
        if rel not in allowed_url_session_files:
            url_match = url_session_pattern.search(line)
            if url_match:
                reject(f"Forbidden network API '{url_match.group(0)}' in {rel}:{lineno}")

logging_pattern = re.compile(
    r"(?<![A-Za-z0-9_])(?:(?:Swift\s*\.\s*)?(?:print|debugPrint|dump)|NSLog|Logger|os_log)\s*\("
    r"|(?<![A-Za-z0-9_])OSLog(?:\s*\(|(?![A-Za-z0-9_]))"
)
guard_files = (
    "Sources/Bufer/System/ClipboardMonitor.swift",
    "Sources/Bufer/System/PasteDispatcher.swift",
    "Sources/Bufer/System/LinkMetadataFetcher.swift",
    "Sources/Bufer/System/LinkHTMLParser.swift",
    "Sources/Bufer/System/VisionImageExtractor.swift",
    "Sources/Bufer/System/SystemServices.swift",
    "Sources/Bufer/App/AppDelegate.swift",
    "Sources/Bufer/History/HistoryViewModel.swift",
    "Sources/Bufer/History/HistoryMediaCache.swift",
    "Sources/Bufer/History/HistoryActionCatalog.swift",
    "Sources/BuferCore/HistoryStore.swift",
    "Sources/BuferCore/ContentClassifier.swift",
    "Sources/BuferCore/BuferConfig.swift",
    "Sources/BuferCore/BuferConstants.swift",
    "Sources/BuferCore/BuferPrivateStorage.swift",
    "Sources/BuferCore/RichTextExtractor.swift",
    "Sources/BuferCore/PrivacyFilter.swift",
)
for relative in guard_files:
    path = repo_root / relative
    if path.is_symlink() or not path.is_file():
        reject(f"Clipboard logging guard target is missing: {relative}")
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError as error:
        reject(f"Could not read {relative}: {error}")
    for lineno, line in enumerate(text.splitlines(), 1):
        match = logging_pattern.search(line)
        if match:
            reject(
                f"Forbidden logging call '{match.group(0)}' in {relative}:{lineno}: "
                "clipboard contents and paths must never be logged"
            )
PY

step "version consistency"
require_calendar_version
require_matching_host_version
require_strictly_increasing_version || exit 1
extract_release_notes >/dev/null || exit 1
print "$canonical_version is consistent"

step "release script tests"
(cd "$release_repo_root" && python3 scripts/test-release-scripts.py)

step "swift build"
(cd "$release_repo_root" && swift build)

step "swift test"
(cd "$release_repo_root" && swift test)

step "package"
"$release_repo_root/scripts/package-app.sh"

step "smoke test"
BUFER_SMOKE_STATIC_ONLY=0 "$release_repo_root/scripts/smoke-test-app.sh" "$app_path"

step "release artifacts"
"$release_repo_root/scripts/build-release-artifacts.sh"

print "\nAll release checks passed for $canonical_version"
