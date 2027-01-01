#!/bin/zsh

set -euo pipefail

repo_root=${0:A:h:h}
cd "$repo_root"

fail() {
  print -u2 "$1"
  exit 1
}

require_command() {
  local tool=$1
  command -v "$tool" >/dev/null 2>&1 || fail "Required tool is missing: $tool"
}

for tool in swift python3 ditto lipo strip codesign plutil; do
  require_command "$tool"
done

info_plist_path="$repo_root/Sources/Bufer/Resources/Bufer-Info.plist"
dist_dir="$repo_root/dist"
app_path="$dist_dir/Bufer.app"

require_replaceable_app_path() {
  if [[ -L "$app_path" ]]; then
    fail "Refusing to replace symlinked application bundle: $app_path"
  fi
  if [[ -e "$app_path" && ! -d "$app_path" ]]; then
    fail "Refusing to replace non-directory application path: $app_path"
  fi
}

if [[ -L "$dist_dir" ]]; then
  fail "Refusing to package into symlinked dist directory: $dist_dir"
fi
if [[ -e "$dist_dir" && ! -d "$dist_dir" ]]; then
  fail "Refusing to package into non-directory dist path: $dist_dir"
fi
require_replaceable_app_path

staging_root=
backup_root=
backup_app=
swapped=0

cleanup() {
  if [[ -n "$staging_root" && -e "$staging_root" ]]; then
    rm -rf "$staging_root"
  fi
  if (( ! swapped )) && [[ -n "$backup_app" && -e "$backup_app" && ! -e "$app_path" ]]; then
    mv "$backup_app" "$app_path" || true
  fi
  if [[ -n "$backup_root" && -e "$backup_root" ]]; then
    if (( swapped )) || [[ -z "$backup_app" || ! -e "$backup_app" ]]; then
      rm -rf "$backup_root"
    fi
  fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

swift build -c release
bin_path=$(swift build -c release --show-bin-path)
executable_path="$bin_path/Bufer"
sparkle_framework_path="$bin_path/Sparkle.framework"

[[ -x "$executable_path" ]] || fail "Release executable is missing: $executable_path"
[[ -d "$sparkle_framework_path" ]] || fail "Sparkle.framework is missing: $sparkle_framework_path"

install -d "$dist_dir"
staging_root=$(mktemp -d "$dist_dir/.package-staging.XXXXXX")
staging_app="$staging_root/Bufer.app"
staged_sparkle="$staging_app/Contents/Frameworks/Sparkle.framework"

install -d "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources" \
  "$staging_app/Contents/Frameworks"

sparkle_macho_file="$staging_root/sparkle-macho.list"
python3 - "$sparkle_framework_path" "$sparkle_macho_file" <<'PY'
import os
import stat
import sys

sparkle_root, output_path = sys.argv[1:3]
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
    failed_path = getattr(error, "filename", None) or sparkle_root
    rel = os.path.relpath(failed_path, sparkle_root)
    reject(f"Could not traverse Sparkle.framework directory {rel}: {error}")


macho_paths = []
for root, dirs, files in os.walk(sparkle_root, followlinks=False, onerror=on_walk_error):
    for name in sorted(dirs):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, sparkle_root)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat Sparkle.framework entry {rel}: {error}")
        mode = entry_stat.st_mode
        if not stat.S_ISLNK(mode) and not stat.S_ISDIR(mode):
            reject(f"Sparkle.framework contains unexpected special file: {rel}")
    for name in sorted(files):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, sparkle_root)
        try:
            entry_stat = os.lstat(full)
        except OSError as error:
            reject(f"Could not stat Sparkle.framework entry {rel}: {error}")
        mode = entry_stat.st_mode
        if stat.S_ISLNK(mode):
            continue
        if not stat.S_ISREG(mode):
            reject(f"Sparkle.framework contains unexpected special file: {rel}")
        fd = None
        try:
            fd = os.open(full, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                reject(f"Sparkle.framework contains unexpected special file: {rel}")
            with os.fdopen(fd, "rb") as handle:
                fd = None
                magic = handle.read(4)
        except OSError as error:
            reject(f"Could not read Sparkle.framework file header {rel}: {error}")
        finally:
            if fd is not None:
                os.close(fd)
        if magic in MACHO_MAGICS:
            macho_paths.append(rel)

with open(output_path, "wb") as handle:
    for path in macho_paths:
        handle.write(path.encode("utf-8") + b"\0")
PY

# ditto keeps the framework's symlinks and sealed resources intact; a copy that
# follows symlinks breaks its code signature.
ditto "$sparkle_framework_path" "$staged_sparkle"
install -m 755 "$executable_path" "$staging_app/Contents/MacOS/Bufer"

app_architectures=$(lipo -archs "$staging_app/Contents/MacOS/Bufer" 2>/dev/null) || {
  print -u2 "Could not inspect Mach-O architectures in $staging_app/Contents/MacOS/Bufer"
  exit 1
}
[[ "$app_architectures" == "arm64" ]] || {
  print -u2 "Release executable must be arm64 only, got: ${app_architectures:-<empty>}"
  exit 1
}

while IFS= read -r -d '' relative_binary; do
  binary="$staged_sparkle/$relative_binary"
  binary_architectures=$(lipo -archs "$binary" 2>/dev/null) || {
    print -u2 "Could not inspect Mach-O architectures in $binary"
    exit 1
  }
  binary_arch_list=(${=binary_architectures})
  (( ${#binary_arch_list[@]} > 0 )) || {
    print -u2 "lipo returned empty architecture list for $binary"
    exit 1
  }
  if (( ${#binary_arch_list[@]} == 1 )); then
    [[ "${binary_arch_list[1]}" == "$app_architectures" ]] || {
      print -u2 "Unexpected architecture in $binary: expected $app_architectures, got $binary_architectures"
      exit 1
    }
    continue
  fi
  (( ${binary_arch_list[(Ie)$app_architectures]} > 0 )) || {
    print -u2 "No $app_architectures slice in $binary ($binary_architectures)"
    exit 1
  }
  lipo "$binary" -thin "$app_architectures" -output "$binary.thin"
  install -m 755 "$binary.thin" "$binary"
  rm -f "$binary.thin"
done < "$sparkle_macho_file"

rm -rf "$staged_sparkle/Versions/B/Headers" \
  "$staged_sparkle/Versions/B/PrivateHeaders" \
  "$staged_sparkle/Versions/B/Modules"
rm -f "$staged_sparkle/Headers" "$staged_sparkle/PrivateHeaders" \
  "$staged_sparkle/Modules"

strip -x "$staging_app/Contents/MacOS/Bufer"

install -m 644 "$info_plist_path" "$staging_app/Contents/Info.plist"
install -m 644 "$repo_root/Sources/Bufer/Resources/Bufer.icns" \
  "$staging_app/Contents/Resources/Bufer.icns"
for language in ru en; do
  install -d "$staging_app/Contents/Resources/$language.lproj"
  install -m 644 \
    "$repo_root/Sources/Bufer/Resources/$language.lproj/Localizable.strings" \
    "$staging_app/Contents/Resources/$language.lproj/Localizable.strings"
  install -m 644 \
    "$repo_root/Sources/Bufer/Resources/$language.lproj/InfoPlist.strings" \
    "$staging_app/Contents/Resources/$language.lproj/InfoPlist.strings"
done

# Sign inner-to-outer and never pass --deep: a deep sign of the outer bundle
# would re-sign Sparkle's helpers and overwrite their hardened runtime flag.
sparkle_xpc_downloader="$staged_sparkle/Versions/B/XPCServices/Downloader.xpc"
sparkle_xpc_installer="$staged_sparkle/Versions/B/XPCServices/Installer.xpc"
sparkle_updater="$staged_sparkle/Versions/B/Updater.app"
sparkle_autoupdate="$staged_sparkle/Versions/B/Autoupdate"
for helper in "$sparkle_xpc_downloader" "$sparkle_xpc_installer" "$sparkle_updater"; do
  [[ -d "$helper" ]] || fail "Sparkle helper is missing: $helper"
done
[[ -f "$sparkle_autoupdate" ]] || fail "Sparkle helper is missing: $sparkle_autoupdate"
is_developer_id_identity() {
  local identity=$1
  if [[ "$identity" == "Developer ID Application:"* ]]; then
    return 0
  fi
  if [[ ! "$identity" =~ '^[0-9A-Fa-f]{40}$' ]]; then
    return 1
  fi
  command -v security >/dev/null 2>&1 || return 1
  local timeout_seconds=${BUFER_KEYCHAIN_TIMEOUT_SECONDS:-20}
  [[ "$timeout_seconds" =~ '^[1-9][0-9]*$' ]] || {
    fail "Timeout for security find-identity must be a positive integer number of seconds, got: $timeout_seconds"
  }
  python3 - "$identity" "$timeout_seconds" <<'PY'
import os
import re
import signal
import subprocess
import sys
import time

target_sha1 = sys.argv[1].upper()
timeout = int(sys.argv[2])

process = None
terminating = False


def ignore_termination_signals():
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal.SIG_IGN)


def terminate_group():
    ignore_termination_signals()
    if process is None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        pass
    deadline = time.monotonic() + 2
    while process.poll() is None and time.monotonic() < deadline:
        time.sleep(0.05)
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass


def handle_signal(signum, _frame):
    global terminating
    ignore_termination_signals()
    if terminating:
        return
    terminating = True
    terminate_group()
    sys.exit(128 + signum)


signal.signal(signal.SIGINT, handle_signal)
signal.signal(signal.SIGTERM, handle_signal)
signal.signal(signal.SIGHUP, handle_signal)

try:
    process = subprocess.Popen(
        ["security", "find-identity", "-v", "-p", "codesigning"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        start_new_session=True,
    )
except OSError:
    sys.exit(1)

try:
    stdout, _ = process.communicate(timeout=timeout)
except subprocess.TimeoutExpired:
    terminate_group()
    sys.exit(1)
except KeyboardInterrupt:
    terminate_group()
    sys.exit(130)

if process.returncode != 0:
    sys.exit(1)

pattern = re.compile(r'^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"([^"]+)"')
for line in stdout.splitlines():
    match = pattern.match(line)
    if match and match.group(1).upper() == target_sha1:
        if match.group(2).startswith("Developer ID Application:"):
            sys.exit(0)
        sys.exit(1)
sys.exit(1)
PY
}

sign_identity=${BUFER_SIGN_IDENTITY:--}
developer_id_status=0
is_developer_id_identity "$sign_identity" || developer_id_status=$?
if (( developer_id_status == 0 )); then
  helper_sign_flags=(--force --sign "$sign_identity" --timestamp --options runtime)
  outer_sign_flags=(--force --sign "$sign_identity" --timestamp --options runtime)
elif (( developer_id_status == 1 )); then
  helper_sign_flags=(--force --sign "$sign_identity" --timestamp=none --options runtime)
  outer_sign_flags=(--force --sign "$sign_identity" --timestamp=none)
else
  exit "$developer_id_status"
fi

codesign "${helper_sign_flags[@]}" "$sparkle_xpc_downloader"
codesign "${helper_sign_flags[@]}" "$sparkle_xpc_installer"
codesign "${helper_sign_flags[@]}" "$sparkle_updater"
codesign "${helper_sign_flags[@]}" "$sparkle_autoupdate"
codesign "${outer_sign_flags[@]}" "$staged_sparkle"

codesign "${outer_sign_flags[@]}" "$staging_app"
codesign --verify --deep --strict --verbose=2 "$staging_app"

plutil -lint "$staging_app/Contents/Info.plist"
BUFER_SMOKE_STATIC_ONLY=1 "$repo_root/scripts/smoke-test-app.sh" "$staging_app"

require_replaceable_app_path

if [[ -e "$app_path" ]]; then
  backup_root=$(mktemp -d "$dist_dir/.package-backup.XXXXXX")
  backup_app="$backup_root/Bufer.app"
  mv "$app_path" "$backup_app"
  if ! mv "$staging_app" "$app_path"; then
    mv "$backup_app" "$app_path" \
      || fail "Failed to replace $app_path and could not restore previous bundle from $backup_app"
    backup_app=
    fail "Failed to replace $app_path; restored previous bundle"
  fi
  swapped=1
  rm -rf "$backup_root"
  backup_root=
  backup_app=
else
  mv "$staging_app" "$app_path"
  swapped=1
fi
rm -rf "$staging_root"
staging_root=

print "Packaged $app_path"
