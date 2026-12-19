#!/bin/zsh

set -euo pipefail
zmodload zsh/system

source "${0:A:h}/release-metadata.sh"
target_app_path=${1:-"$app_path"}
target_app_path=${target_app_path:A}
info_plist="$target_app_path/Contents/Info.plist"
executable="$target_app_path/Contents/MacOS/Bufer"
resources_dir="$target_app_path/Contents/Resources"
icon="$resources_dir/Bufer.icns"
smoke_pids=()
typeset -A smoke_start_tokens
macho_candidates_file=
smoke_temp_root=

# Ownership comes from the launch itself: the pid is this shell's child and the
# kernel start time protects against a recycled pid during cleanup.
process_field() {
  local pid=$1 column=$2 value
  value=$(ps -p "$pid" -o "$column=" 2>/dev/null) || return 1
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  [[ -n "$value" ]] || return 1
  print -r -- "$value"
}

process_start_token() {
  process_field "$1" lstart
}

process_state() {
  process_field "$1" stat
}

process_is_present() {
  local pid=$1
  [[ "$pid" == <-> ]] || return 1
  kill -0 "$pid" 2>/dev/null
}

process_classification() {
  local pid=$1 expected=${smoke_start_tokens[$1]:-} state current
  [[ "$pid" == <-> ]] || {
    print unclear
    return
  }
  state=$(process_state "$pid") || {
    print gone
    return
  }
  [[ "$state" == Z* ]] && {
    print gone
    return
  }
  [[ -n "$expected" ]] || {
    print unclear
    return
  }
  current=$(process_start_token "$pid") || {
    print unclear
    return
  }
  if [[ "$current" == "$expected" ]]; then
    print owned
  else
    print unclear
  fi
}

require_owned_running() {
  local pid=$1 message=$2
  case "$(process_classification "$pid")" in
    owned)
      return 0
      ;;
    gone)
      print -u2 "$message"
      return 1
      ;;
    *)
      print -u2 "Cannot verify ownership of launched process $pid; refusing to signal or continue"
      return 1
      ;;
  esac
}

launched_pid=
launch_instance() {
  local pid token
  env BUFER_DATA_DIR="$bufer_data_dir" BUFER_DISABLE_UPDATER=1 BUFER_DISABLE_LINK_PREVIEWS=1 "$executable" >/dev/null 2>&1 &
  pid=$!
  [[ "$pid" == <-> && "$pid" != 0 ]] || fail "Could not start application: $target_app_path"
  smoke_pids+=("$pid")
  if token=$(process_start_token "$pid"); then
    smoke_start_tokens[$pid]="$token"
  fi
  launched_pid=$pid
}

session_is_busy() {
  [[ ! -L "$instance_lock" ]] || fail "Refusing to use symlinked session lock: $instance_lock"
  [[ -e "$instance_lock" ]] || return 1
  local lock_fd
  if zsystem flock -t 0 -f lock_fd "$instance_lock" 2>/dev/null; then
    zsystem flock -u "$lock_fd" 2>/dev/null || true
    return 1
  fi
  return 0
}

cleanup_smoke_processes() {
  local pid deadline
  if (( ${#smoke_pids[@]} == 0 )); then
    return 0
  fi

  for pid in "${smoke_pids[@]}"; do
    case "$(process_classification "$pid")" in
      owned)
        kill -TERM "$pid" 2>/dev/null || true
        ;;
      unclear)
        if process_is_present "$pid"; then
          print -u2 "Refusing to signal process $pid: ownership is unclear"
        fi
        ;;
    esac
  done

  deadline=$((SECONDS + 5))
  while (( SECONDS < deadline )); do
    local -i alive=0
    for pid in "${smoke_pids[@]}"; do
      if [[ "$(process_classification "$pid")" == owned ]]; then
        alive=1
      fi
    done
    if (( alive == 0 )); then
      return 0
    fi
    sleep 0.1
  done

  for pid in "${smoke_pids[@]}"; do
    if [[ "$(process_classification "$pid")" == owned ]]; then
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done
  return 0
}

cleanup() {
  cleanup_smoke_processes || true
  if [[ -n "$smoke_temp_root" ]]; then
    rm -rf "$smoke_temp_root"
  fi
  if [[ -n "$macho_candidates_file" ]]; then
    rm -f "$macho_candidates_file"
  fi
}

compare_resources() {
  local directory=$1 label=$2
  shift 2
  local -a expected=("$@") actual=()
  [[ -d "$directory" ]] || fail "${label} resources directory is missing: $directory"
  while IFS= read -r -d '' entry; do
    actual+=("${entry:t}")
  done < <(find "$directory" -mindepth 1 -maxdepth 1 -print0)
  expected=(${(o)expected})
  actual=(${(o)actual})
  local expected_list=${(j:, :)expected}
  local actual_list=${(j:, :)actual}
  [[ "${(j:,:)actual}" == "${(j:,:)expected}" ]] \
    || fail "${label} Contents/Resources must contain exactly [${expected_list}]; found [${actual_list}]"
}

verify_strings_file() {
  local file=$1 source_file=$2 label=$3
  [[ -f "$file" && ! -L "$file" ]] \
    || fail "${label} must be a regular file, not a symlink"
  [[ -s "$file" ]] \
    || fail "${label} is missing or empty"
  plutil -lint "$file" >/dev/null 2>&1 \
    || fail "${label} failed syntax check"
  [[ -f "$source_file" && ! -L "$source_file" ]] \
    || fail "Source ${label} is missing: $source_file"
  cmp -s "$file" "$source_file" \
    || fail "${label} does not match source table"
}

verify_localization_bundle() {
  local lproj_dir=$1 language=$2 label=$3
  local -a actual=()
  local entry

  [[ -d "$lproj_dir" && ! -L "$lproj_dir" ]] \
    || fail "${label} localization directory is missing or not a directory: $lproj_dir"

  while IFS= read -r -d '' entry; do
    actual+=("${entry:t}")
  done < <(find "$lproj_dir" -mindepth 1 -maxdepth 1 -print0)
  actual=(${(o)actual})
  if (( ${#actual[@]} != 2 )) \
    || [[ "${actual[1]}" != "InfoPlist.strings" ]] \
    || [[ "${actual[2]}" != "Localizable.strings" ]]; then
    local actual_list=${(j:, :)actual}
    fail "${label} must contain exactly [InfoPlist.strings, Localizable.strings]; found [${actual_list}]"
  fi

  verify_strings_file \
    "$lproj_dir/InfoPlist.strings" \
    "$release_repo_root/Sources/Bufer/Resources/$language.lproj/InfoPlist.strings" \
    "${label}/InfoPlist.strings"
  verify_strings_file \
    "$lproj_dir/Localizable.strings" \
    "$release_repo_root/Sources/Bufer/Resources/$language.lproj/Localizable.strings" \
    "${label}/Localizable.strings"

  local expected_display_name=Bufer
  local display_name
  display_name=$(plutil -extract CFBundleDisplayName raw -o - "$lproj_dir/InfoPlist.strings" 2>/dev/null) \
    || fail "${label}/InfoPlist.strings is missing CFBundleDisplayName"
  [[ "$display_name" == "$expected_display_name" ]] \
    || fail "${label}/InfoPlist.strings CFBundleDisplayName must be '${expected_display_name}', got '${display_name}'"

  local expected_bundle_name=Bufer
  local bundle_name
  bundle_name=$(plutil -extract CFBundleName raw -o - "$lproj_dir/InfoPlist.strings" 2>/dev/null) \
    || fail "${label}/InfoPlist.strings is missing CFBundleName"
  [[ "$bundle_name" == "$expected_bundle_name" ]] \
    || fail "${label}/InfoPlist.strings CFBundleName must be '${expected_bundle_name}', got '${bundle_name}'"
}

is_installed_app_path() {
  local candidate=${1:A}
  local system_applications_dir=${BUFER_SMOKE_SYSTEM_APPLICATIONS_DIR:-/Applications}
  local -a installed_paths=(
    "$system_applications_dir/Bufer.app"
    "$HOME/Applications/Bufer.app"
  )
  local installed
  for installed in "${installed_paths[@]}"; do
    if [[ "$candidate" == "${installed:A}" ]]; then
      return 0
    fi
  done
  return 1
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "${BUFER_SMOKE_STATIC_ONLY:-0}" != "1" ]] && is_installed_app_path "$target_app_path"; then
  fail "Refusing to run full smoke test against an installed copy: $target_app_path (use BUFER_SMOKE_STATIC_ONLY=1 for static checks)"
fi

[[ -d "$target_app_path" ]] || fail "Application bundle is missing: $target_app_path"
[[ -x "$executable" ]] || fail "Application executable is not executable: $executable"

plutil -lint "$info_plist"

canonical_feed_url="$release_project_url/releases/latest/download/appcast.xml"
python3 - "$info_plist_path" "$info_plist" "$canonical_feed_url" <<'PY'
import base64
import plistlib
import re
import sys

source_path, host_path, canonical_feed_url = sys.argv[1:4]


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def type_name(value):
    return type(value).__name__


def load_plist(path, label):
    try:
        with open(path, "rb") as handle:
            data = plistlib.load(handle)
    except Exception as error:
        fail(f"{label} is not a valid plist: {error}")
    if type(data) is not dict:
        fail(f"{label} root must be a dictionary, got {type_name(data)}")
    return data


def require_str(plist, key, expected=None, *, label, message=None):
    if key not in plist:
        fail(message or f"{label} is missing string {key}")
    value = plist[key]
    if type(value) is not str:
        fail(f"{label} {key} must be a string, got {type_name(value)}")
    if expected is not None and value != expected:
        if message:
            fail(f"{message}: expected '{expected}', got '{value}'")
        fail(f"Unexpected {label} {key}: expected '{expected}', got '{value}'")
    return value


def require_bool(plist, key, expected, *, label, message):
    if key not in plist:
        fail(f"{label} is missing boolean {key}")
    value = plist[key]
    if type(value) is not bool:
        fail(f"{label} {key} must be a boolean, got {type_name(value)}")
    if value is not expected:
        fail(message)
    return value


def require_int(plist, key, *, label):
    if key not in plist:
        fail(f"{label} is missing integer {key}")
    value = plist[key]
    if type(value) is not int:
        fail(f"{label} {key} must be an integer, got {type_name(value)}")
    return value


source_info = load_plist(source_path, "Source Info.plist")
host_info = load_plist(host_path, "Packaged Info.plist")

require_str(
    host_info, "CFBundleIdentifier", "dev.gotacat.Bufer",
    label="Packaged Info.plist", message="Unexpected CFBundleIdentifier",
)
require_str(
    host_info, "CFBundleDisplayName", "Bufer",
    label="Packaged Info.plist", message="Unexpected CFBundleDisplayName",
)
require_str(
    host_info, "CFBundleName", "Bufer",
    label="Packaged Info.plist", message="Unexpected CFBundleName",
)
require_str(
    host_info, "CFBundleDevelopmentRegion", "ru",
    label="Packaged Info.plist", message="Unexpected CFBundleDevelopmentRegion",
)
require_str(
    host_info, "CFBundleExecutable", "Bufer",
    label="Packaged Info.plist", message="Packaged Info.plist must set CFBundleExecutable=Bufer",
)
require_str(
    host_info, "CFBundlePackageType", "APPL",
    label="Packaged Info.plist", message="Packaged Info.plist must set CFBundlePackageType=APPL",
)
require_bool(
    host_info, "LSUIElement", True,
    label="Packaged Info.plist", message="Packaged Info.plist must set LSUIElement=true",
)
require_str(
    host_info, "LSMinimumSystemVersion", "26.0",
    label="Packaged Info.plist", message="Packaged Info.plist LSMinimumSystemVersion must be 26.0",
)
require_str(
    host_info, "CFBundleIconFile", "Bufer.icns",
    label="Packaged Info.plist", message="Packaged Info.plist must set CFBundleIconFile=Bufer.icns",
)

for plist_obj, label in ((source_info, "Source Info.plist"), (host_info, "Packaged Info.plist")):
    feed = require_str(plist_obj, "SUFeedURL", label=label)
    if not feed.startswith("https://"):
        fail(f"{label} SUFeedURL must be served over HTTPS: {feed}")
    if feed != canonical_feed_url:
        fail(f"{label} SUFeedURL does not match canonical feed URL {canonical_feed_url}: {feed}")
if host_info["SUFeedURL"] != source_info["SUFeedURL"]:
    fail(f"SUFeedURL does not match Bufer-Info.plist: {host_info['SUFeedURL']}")

source_key = require_str(source_info, "SUPublicEDKey", label="Source Info.plist")
packaged_key = require_str(host_info, "SUPublicEDKey", label="Packaged Info.plist")
key_pattern = re.compile(r"^[A-Za-z0-9+/]{43}=$")
for key_val, label in ((packaged_key, "Packaged Info.plist"), (source_key, "Source Info.plist")):
    if not key_pattern.match(key_val):
        fail(f"{label} SUPublicEDKey must be a 32-byte base64 Ed25519 public key")
    try:
        decoded = base64.b64decode(key_val, validate=True)
    except Exception:
        fail(f"{label} SUPublicEDKey is not valid base64")
    if len(decoded) != 32:
        fail(f"{label} SUPublicEDKey must decode to exactly 32 bytes, got {len(decoded)}")
if packaged_key != source_key:
    fail("SUPublicEDKey does not match Bufer-Info.plist")

require_bool(
    source_info, "SUEnableAutomaticChecks", True,
    label="Source Info.plist",
    message="Source Info.plist must enable SUEnableAutomaticChecks",
)
require_bool(
    host_info, "SUEnableAutomaticChecks", True,
    label="Packaged Info.plist",
    message="SUEnableAutomaticChecks must be true so automatic update checks stay enabled",
)

require_bool(
    source_info, "SUAutomaticallyUpdate", False,
    label="Source Info.plist",
    message="Source Info.plist must disable SUAutomaticallyUpdate so the user confirms installation",
)
require_bool(
    host_info, "SUAutomaticallyUpdate", False,
    label="Packaged Info.plist",
    message="SUAutomaticallyUpdate must be false so the user confirms installation",
)

for plist_obj, label in ((source_info, "Source Info.plist"), (host_info, "Packaged Info.plist")):
    interval = require_int(plist_obj, "SUScheduledCheckInterval", label=label)
    if interval <= 0:
        fail(f"{label} SUScheduledCheckInterval must be a positive integer: {interval}")
    if interval != 86400:
        fail(f"{label} SUScheduledCheckInterval does not match required 86400: {interval}")

for plist_obj, label in ((source_info, "Source Info.plist"), (host_info, "Packaged Info.plist")):
    if "SUEnableSystemProfiling" in plist_obj:
        value = plist_obj["SUEnableSystemProfiling"]
        if type(value) is not bool:
            fail(
                f"{label} SUEnableSystemProfiling must be a boolean, "
                f"got {type_name(value)}"
            )
        if value is not False:
            fail(f"{label} SUEnableSystemProfiling must be false")

source_short_version = require_str(source_info, "CFBundleShortVersionString", label="Source Info.plist")
source_bundle_version = require_str(source_info, "CFBundleVersion", label="Source Info.plist")

require_str(
    host_info, "CFBundleShortVersionString", source_short_version,
    label="Packaged Info.plist",
    message="Packaged CFBundleShortVersionString does not match Bufer-Info.plist",
)
require_str(
    host_info, "CFBundleVersion", source_bundle_version,
    label="Packaged Info.plist",
    message="Packaged CFBundleVersion does not match Bufer-Info.plist",
)
PY

bundle_identifier="dev.gotacat.Bufer"

compare_resources "$resources_dir" "Host" Bufer.icns ru.lproj en.lproj
for language in ru en; do
  verify_localization_bundle \
    "$resources_dir/$language.lproj" \
    "$language" \
    "Host $language.lproj"
done
[[ -s "$icon" ]] || fail "Application icon is missing or empty: $icon"

sparkle_framework="$target_app_path/Contents/Frameworks/Sparkle.framework"
[[ -d "$sparkle_framework" ]] \
  || fail "Sparkle.framework is missing from the bundle: $sparkle_framework"

executable_architectures=$(lipo -archs "$executable" 2>/dev/null) \
  || fail "Application executable is not a Mach-O binary: $executable"
[[ "$executable_architectures" == "arm64" ]] \
  || fail "Application executable must be arm64 only, got: $executable_architectures"

macho_candidates_file=$(mktemp "${TMPDIR:-/tmp}/bufer-macho.XXXXXX")
python3 - "$target_app_path" "$executable" "$macho_candidates_file" <<'PY' || exit 1
import os
import stat
import sys

app_path, host_exec, output_path = sys.argv[1:4]
canonical_app = os.path.realpath(app_path)
canonical_prefix = canonical_app.rstrip("/") + "/"
skip_execs = {os.path.realpath(host_exec)}

PRIVATE_NAMES = {".claude", ".agents", ".git", "SKILL.md", "AGENTS.md", "CLAUDE.md"}
HEADER_DIRS = {"Headers", "PrivateHeaders", "Modules"}
HEADER_SUFFIXES = (".h", ".modulemap", ".swiftmodule", ".swiftinterface")
MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce",
    b"\xfe\xed\xfa\xcf",
    b"\xce\xfa\xed\xfe",
    b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe",
    b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf",
    b"\xbf\xba\xfe\xca",
}


def reject(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def on_walk_error(error):
    failed_path = getattr(error, "filename", None) or app_path
    rel = os.path.relpath(failed_path, app_path)
    reject(f"Could not traverse bundle directory {rel}: {error}")


def check_entry(path, relative, is_dir, is_link):
    parts = relative.split("/")
    for component in parts:
        if component in PRIVATE_NAMES:
            reject(f"Bundle contains private file: {relative}")
    if any(component in HEADER_DIRS for component in parts):
        reject(f"Bundle contains Sparkle header material: {relative}")
    if relative.endswith(HEADER_SUFFIXES):
        reject(f"Bundle contains Sparkle header material: {relative}")
    if is_dir and not is_link and relative.endswith(".bundle"):
        reject(f"Bundle contains SwiftPM resource bundle: {relative}")
    if is_link:
        target = os.readlink(path)
        if os.path.isabs(target):
            reject(f"Bundle symlink must be relative: {relative} -> {target}")
        if not os.path.exists(path):
            reject(f"Bundle symlink is broken: {relative} -> {target}")
        resolved = os.path.realpath(path)
        if not (resolved == canonical_app or resolved.startswith(canonical_prefix)):
            reject(f"Bundle symlink escapes the bundle: {relative} -> {target}")


macho_paths = []
for root, dirs, files in os.walk(app_path, followlinks=False, onerror=on_walk_error):
    for name in sorted(dirs):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, app_path)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat bundle entry {rel}: {error}")
        mode = entry_stat.st_mode
        is_link = stat.S_ISLNK(mode)
        check_entry(full, rel, is_dir=True, is_link=is_link)
        if not is_link and not stat.S_ISDIR(mode):
            reject(f"Bundle contains unexpected special file: {rel}")
    for name in sorted(files):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, app_path)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat bundle entry {rel}: {error}")
        mode = entry_stat.st_mode
        is_link = stat.S_ISLNK(mode)
        check_entry(full, rel, is_dir=False, is_link=is_link)
        if is_link:
            continue
        if not stat.S_ISREG(mode):
            reject(f"Bundle contains unexpected special file: {rel}")
        if os.path.realpath(full) in skip_execs:
            continue
        fd = None
        try:
            fd = os.open(full, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                reject(f"Bundle contains unexpected special file: {rel}")
            with os.fdopen(fd, "rb") as handle:
                fd = None
                magic = handle.read(4)
        except OSError as error:
            reject(f"Could not read bundle file header {rel}: {error}")
        finally:
            if fd is not None:
                os.close(fd)
        if magic in MACHO_MAGICS:
            macho_paths.append(full)

with open(output_path, "wb") as handle:
    for path in macho_paths:
        handle.write(path.encode("utf-8") + b"\0")
PY

while IFS= read -r -d '' binary; do
  relative_binary=${binary#"$target_app_path"/}
  architectures=$(lipo -archs "$binary" 2>/dev/null) \
    || fail "Could not inspect Mach-O architectures for bundle binary: $relative_binary"
  [[ -n "$architectures" ]] \
    || fail "lipo returned empty architecture list for bundle binary: $relative_binary"
  [[ "$architectures" == "arm64" ]] \
    || fail "Bundle binary must be arm64 only: $relative_binary ($architectures)"
done < "$macho_candidates_file"
rm -f "$macho_candidates_file"
macho_candidates_file=

verify_sparkle_runtime_helper() {
  local component_path=$1 label=$2 kind=$3
  if [[ "$kind" == "dir" ]]; then
    [[ -d "$component_path" && ! -L "$component_path" ]] \
      || fail "${label} is missing from the bundle: $component_path"
  else
    [[ -f "$component_path" && ! -L "$component_path" ]] \
      || fail "${label} is missing from the bundle: $component_path"
  fi
  local codesign_info
  codesign_info=$(codesign -dv "$component_path" 2>&1) \
    || fail "Could not inspect code signature of ${label}: $component_path"
  print -r -- "$codesign_info" | grep -Eq 'flags=0x[0-9a-fA-F]+\(([^,)]+,)*runtime(,[^,)]+)*\)' \
    || fail "${label} must retain the hardened runtime flag: $component_path"
}

for xpc_helper in Downloader.xpc Installer.xpc; do
  verify_sparkle_runtime_helper \
    "$sparkle_framework/Versions/B/XPCServices/$xpc_helper" \
    "Sparkle XPC helper" \
    dir
done
verify_sparkle_runtime_helper \
  "$sparkle_framework/Versions/B/Updater.app" \
  "Sparkle updater helper" \
  dir
verify_sparkle_runtime_helper \
  "$sparkle_framework/Versions/B/Autoupdate" \
  "Sparkle Autoupdate helper" \
  file

codesign --verify --deep --strict --verbose=2 "$target_app_path" \
  || fail "Code signature verification failed: $target_app_path"

if [[ "${BUFER_SMOKE_STATIC_ONLY:-0}" == "1" ]]; then
  print "Static checks passed: $target_app_path"
  exit 0
fi

if [[ -n "${BUFER_SMOKE_DATA_DIR:-}" ]]; then
  smoke_data_dir_raw=$BUFER_SMOKE_DATA_DIR
  while [[ "$smoke_data_dir_raw" == */ && "$smoke_data_dir_raw" != "/" ]]; do
    smoke_data_dir_raw=${smoke_data_dir_raw%/}
  done
  [[ -n "$smoke_data_dir_raw" ]] || smoke_data_dir_raw=/
  if [[ -L "$smoke_data_dir_raw" ]]; then
    fail "Refusing to use symlinked BUFER_SMOKE_DATA_DIR: $BUFER_SMOKE_DATA_DIR"
  fi
  if [[ -e "$smoke_data_dir_raw" && ! -d "$smoke_data_dir_raw" ]]; then
    fail "BUFER_SMOKE_DATA_DIR is not a directory: $BUFER_SMOKE_DATA_DIR"
  fi
  bufer_data_dir=${smoke_data_dir_raw:A}
  if [[ "$bufer_data_dir" == "/" ]]; then
    fail "Refusing to use root directory as BUFER_SMOKE_DATA_DIR"
  fi
  install -d -m 700 "$bufer_data_dir"
else
  smoke_temp_root=$(mktemp -d "${TMPDIR:-/tmp}/bufer-smoke.XXXXXX")
  bufer_data_dir="$smoke_temp_root/data"
  mkdir -m 700 "$bufer_data_dir"
fi
instance_lock="$bufer_data_dir/$bundle_identifier.instance.lock"
if [[ -L "$instance_lock" ]]; then
  fail "Refusing to use symlinked session lock: $instance_lock"
fi
if session_is_busy; then
  print -u2 "Another copy of Bufer already owns this user session (bundle $bundle_identifier)."
  print -u2 "Session lock is held: $instance_lock"
  print -u2 "Quit the running copy before running the smoke test."
  exit 1
fi

launch_instance
primary_pid=$launched_pid
primary_ready=0
deadline=$((SECONDS + 5))
while true; do
  if [[ -L "$instance_lock" ]]; then
    fail "Refusing to use symlinked session lock: $instance_lock"
  fi
  if session_is_busy; then
    primary_ready=1
    break
  fi
  if ! primary_state=$(process_state "$primary_pid") || [[ "$primary_state" == Z* ]]; then
    fail "Application exited during smoke test: $target_app_path"
  fi
  if (( SECONDS >= deadline )); then
    break
  fi
  sleep 0.05
done
if ! require_owned_running "$primary_pid" "Application exited during smoke test: $target_app_path"; then
  exit 1
fi
if (( ! primary_ready )); then
  fail "Application did not claim the user session lock: $instance_lock"
fi

launch_instance
second_pid=$launched_pid
deadline=$((SECONDS + 5))
while true; do
  case "$(process_classification "$second_pid")" in
    owned)
      if (( SECONDS >= deadline )); then
        fail "Second instance did not exit within 5 seconds: $second_pid"
      fi
      sleep 0.1
      ;;
    gone)
      break
      ;;
    *)
      fail "Cannot verify ownership of launched process $second_pid; refusing to signal or continue"
      ;;
  esac
done

if wait "$second_pid"; then
  second_status=0
else
  second_status=$?
fi
if (( second_status != 0 )); then
  fail "Second instance exited with status $second_status: $target_app_path"
fi
if ! require_owned_running "$primary_pid" "The original instance exited during smoke test: $target_app_path"; then
  exit 1
fi

print "Smoke test passed: $target_app_path"
