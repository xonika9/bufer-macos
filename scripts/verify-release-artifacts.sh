#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

require_release_notes=1
force_release_notes=0
if (( $# >= 1 )) && [[ "$1" == "--require-release-notes" ]]; then
  force_release_notes=1
  shift
fi

(( $# <= 1 )) || fail "Usage: scripts/verify-release-artifacts.sh [--require-release-notes] [artifact-directory]"
if (( $# == 1 )); then
  if (( ! force_release_notes )); then
    require_release_notes=0
  fi
  release_dir=${1:A}
  dmg_path="$release_dir/$dmg_name"
  appcast_path="$release_dir/appcast.xml"
  checksums_path="$release_dir/SHA256SUMS"
  release_notes_path="$release_dir/RELEASE_NOTES.md"
fi

if [[ -L "$dmg_path" ]]; then
  fail "Disk image must be a regular file, not a symlink: $dmg_path"
fi
[[ -f "$dmg_path" ]] || fail "Disk image is missing: $dmg_path"
if [[ -L "$appcast_path" ]]; then
  fail "Update metadata must be a regular file, not a symlink: $appcast_path"
fi
[[ -f "$appcast_path" ]] || fail "Update metadata is missing: $appcast_path"
if [[ -L "$checksums_path" ]]; then
  fail "Checksums must be a regular file, not a symlink: $checksums_path"
fi
[[ -f "$checksums_path" ]] || fail "Checksums are missing: $checksums_path"
text_artifacts=("$appcast_path" "$checksums_path")
if [[ -L "$release_notes_path" ]]; then
  fail "Release notes must be a regular file, not a symlink: $release_notes_path"
elif [[ -f "$release_notes_path" ]]; then
  if (( require_release_notes )) && [[ ! -s "$release_notes_path" ]]; then
    fail "Release notes are empty: $release_notes_path"
  fi
  text_artifacts+=("$release_notes_path")
elif [[ -e "$release_notes_path" ]]; then
  fail "Release notes must be a regular file: $release_notes_path"
elif (( require_release_notes )); then
  fail "Release notes are missing: $release_notes_path"
fi

[[ "$feed_url" == https://* ]] || fail "Update feed must be HTTPS: $feed_url"
[[ -n "$public_ed_key" ]] || fail "SUPublicEDKey is not set in the application"

signature=$(python3 - \
  "$appcast_path" "$checksums_path" "$dmg_path" "$dmg_name" \
  "$canonical_version" "$display_version" "$download_url_prefix$dmg_name" <<'PY'
import base64
import binascii
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

(
    appcast_path, checksums_path, dmg_path, dmg_name,
    canonical_version, display_version, expected_url,
) = sys.argv[1:]
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def reject(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


try:
    appcast_text = Path(appcast_path).read_bytes().decode("utf-8-sig")
except OSError:
    reject("Update metadata could not be read")
except UnicodeDecodeError:
    reject("Update metadata is not valid UTF-8")
if re.search(r"<!\s*(?:DOCTYPE|ENTITY)\b", appcast_text, re.IGNORECASE):
    reject("Update metadata must not contain XML DOCTYPE or ENTITY declarations")
try:
    root = ET.fromstring(appcast_text)
except ET.ParseError as error:
    if error.position:
        line, column = error.position
        reject(f"Update metadata is not valid XML (line {line}, column {column})")
    reject("Update metadata is not valid XML")
if root.tag != "rss":
    reject("Update metadata root element must be <rss>")
channels = root.findall("channel")
if len(channels) != 1:
    reject(f"Update metadata must contain exactly one <channel>; found {len(channels)}")
items = channels[0].findall("item")
if len(items) != 1:
    reject(f"Update metadata must contain exactly one update <item>; found {len(items)}")
item = items[0]


def single_child_text(tag, description):
    matches = item.findall(tag)
    if len(matches) != 1:
        reject(f"Update metadata must contain exactly one {description}; found {len(matches)}")
    return (matches[0].text or "").strip()


if single_child_text(SPARKLE + "version", "sparkle:version element") != canonical_version:
    reject(f"Update metadata does not describe version {canonical_version}")
if single_child_text(SPARKLE + "shortVersionString", "sparkle:shortVersionString element") != display_version:
    reject(f"Update metadata does not show version {display_version}")


def check_https(link):
    if link.startswith("http://"):
        reject("Update metadata contains a plain HTTP address")
    if link and not link.startswith("https://"):
        reject("Update metadata link is not HTTPS")


# XML namespace declarations are not attributes or link text here, so the
# Sparkle namespace URI is not mistaken for a plain HTTP link.
for element in root.iter():
    for name, value in element.attrib.items():
        local_name = name.rsplit("}", 1)[-1]
        if local_name in {"url", "href"} or local_name.lower().endswith("link"):
            check_https(value.strip())
    local_element = element.tag.rsplit("}", 1)[-1]
    if local_element == "link" or local_element.lower().endswith("link"):
        check_https((element.text or "").strip())

enclosures = item.findall("enclosure")
if len(enclosures) != 1:
    reject(f"Update metadata must contain exactly one enclosure; found {len(enclosures)}")
enclosure = enclosures[0]
enclosure_url = enclosure.get("url", "").strip()
if enclosure_url != expected_url:
    reject(f"Update metadata does not point at {expected_url}")
expected_length = str(Path(dmg_path).stat().st_size)
declared_length = enclosure.get("length", "").strip()
if declared_length != expected_length:
    reject(
        f"Update metadata enclosure length "
        f"does not match disk image size {expected_length}"
    )
signature = enclosure.get(SPARKLE + "edSignature", "").strip()
if not signature:
    reject("Update metadata carries no EdDSA signature")
if not re.fullmatch(r"[A-Za-z0-9+/]{86}==", signature):
    reject("Update metadata carries a malformed EdDSA signature")
try:
    decoded_signature = base64.b64decode(signature, validate=True)
except (binascii.Error, ValueError):
    reject("Update metadata carries a malformed EdDSA signature")
if len(decoded_signature) != 64:
    reject("Update metadata carries a malformed EdDSA signature")

try:
    checksums = Path(checksums_path).read_text(encoding="utf-8")
except OSError:
    reject("Checksums could not be read")
except UnicodeDecodeError:
    reject("Checksums are not valid UTF-8")
if not checksums:
    reject("Checksums file is empty")
expected_files = {dmg_name, "appcast.xml"}
seen = {}
for number, line in enumerate(checksums.splitlines(), start=1):
    match = re.fullmatch(r"([0-9A-Fa-f]{64}) [ *](.+)", line)
    if match is None:
        reject(f"Checksums contain a malformed entry on line {number}")
    name = match.group(2)
    if name not in expected_files:
        reject(f"Checksums contain an unexpected extra entry on line {number}")
    if name in seen:
        reject(f"Checksums contain a duplicate entry for: {name}")
    seen[name] = match.group(1)
for name in sorted(expected_files - set(seen)):
    reject(f"Checksums are missing an entry for: {name}")
print(signature)
PY
) || exit 1
[[ -n "$signature" ]] || fail "Could not read the EdDSA signature"

[[ -x "$sparkle_tools/sign_update" ]] || fail "Signature verifier is missing: sign_update. Run 'swift build' first."
sign_verify_output=$(run_with_timeout "$keychain_timeout_seconds" "sign_update" \
  "$sparkle_tools/sign_update" --verify "$dmg_path" "$signature" 2>&1) && sign_verify_status=0 || sign_verify_status=$?
if (( sign_verify_status != 0 )); then
  if (( sign_verify_status == 124 )) \
    && [[ "$sign_verify_output" == *"Timed out waiting for sign_update after ${keychain_timeout_seconds}s"* ]]; then
    print -u2 "Timed out waiting for sign_update after ${keychain_timeout_seconds}s (macOS Keychain may be waiting for interactive approval)"
    fail "Timed out verifying the disk image signature with sign_update"
  fi
  fail "The disk image does not match the published signature"
fi

# Sparkle's sign_update --verify checks against the Keychain key pair, so also
# check the published signature directly against the trusted source public key.
command -v swift >/dev/null 2>&1 || fail "Signature verifier is missing: swift"
if ! swift - "$dmg_path" "$public_ed_key" "$signature" >/dev/null 2>&1 <<'SWIFT'
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4,
      let publicKeyData = Data(base64Encoded: arguments[2]), publicKeyData.count == 32,
      let signatureData = Data(base64Encoded: arguments[3]), signatureData.count == 64,
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData),
      let message = try? Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .mappedIfSafe)
else {
  exit(1)
}
exit(publicKey.isValidSignature(signatureData, for: message) ? 0 : 1)
SWIFT
then
  fail "The disk image does not match the trusted signature in SUPublicEDKey"
fi

(
  cd "$release_dir"
  shasum -a 256 --check --status SHA256SUMS >/dev/null 2>&1
) || fail "Checksums do not match the artifacts"

# A private EdDSA key is 32 bytes (new format) or 96 bytes (old format) when
# base64-decoded and must never leave the Keychain. The public key, signature
# and hexadecimal checksums are expected and allowed.
command -v python3 >/dev/null 2>&1 || fail "Secret scanner is missing: python3"
if ! offending_artifact=$(python3 - "$signature" "$public_ed_key" "${text_artifacts[@]}" <<'PY'
import base64
import binascii
from pathlib import Path
import re
import sys

signature, public_key = sys.argv[1:3]
paths = sys.argv[3:]

SECRET_PATTERNS = (
    re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY"),
    re.compile(r"(?<![A-Za-z0-9_-])gh[pousr]_[A-Za-z0-9_]{20,}"),
    re.compile(r"(?<![A-Za-z0-9_-])github_pat_[A-Za-z0-9_]{20,}"),
    re.compile(r"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{16,}"),
    re.compile(r"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"),
    re.compile(r"(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}"),
    re.compile(r"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}(?![A-Za-z0-9_-])"),
)


URL_RE = re.compile(r"https?://[^\s<>\"'()\[\]`]+", re.IGNORECASE)


def decode(token):
    if len(token) % 4 == 1:
        return None
    padded = token + "=" * (-len(token) % 4)
    try:
        return base64.b64decode(padded, validate=True)
    except (binascii.Error, ValueError):
        return None


allowed_keys = {public_key, signature}
public_key_bytes = decode(public_key)
signature_bytes = decode(signature)

for path in paths:
    with open(path, "r", encoding="utf-8", errors="replace") as artifact:
        text = artifact.read()
    sanitized = text
    for allowed in allowed_keys:
        if allowed:
            sanitized = sanitized.replace(allowed, "")
    for pattern in SECRET_PATTERNS:
        if pattern.search(sanitized):
            print(Path(path).name)
            sys.exit(1)
    base64_scan_text = URL_RE.sub(" ", text)
    for token in re.findall(
        r"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]+={0,2}(?![A-Za-z0-9+/=])",
        base64_scan_text,
    ):
        if token in allowed_keys:
            continue
        decoded = decode(token)
        if decoded is not None and (
            decoded == public_key_bytes
            or (len(decoded) == 64 and decoded == signature_bytes)
        ):
            continue
        if len(token) >= 100 or (
            decoded is not None and len(decoded) in (32, 96)
        ):
            print(Path(path).name)
            sys.exit(1)
PY
); then
  fail "Unexpected secret-looking value in ${offending_artifact:-release artifacts}"
fi

print "Release artifacts verified for $canonical_version"
