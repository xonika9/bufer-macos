#!/bin/zsh

set -euo pipefail

repo_root=${0:A:h:h}
cd "$repo_root"

swift build -c release
bin_path=$(swift build -c release --show-bin-path)
executable_path="$bin_path/Bufer"
sparkle_framework_path="$bin_path/Sparkle.framework"
info_plist_path="$repo_root/Sources/Bufer/Resources/Bufer-Info.plist"
app_path="$repo_root/dist/Bufer.app"
staging_root=$(mktemp -d "${TMPDIR:-/tmp}/bufer-package.XXXXXX")
staging_app="$staging_root/Bufer.app"
staged_sparkle="$staging_app/Contents/Frameworks/Sparkle.framework"

cleanup() {
  rm -rf "$staging_root"
}
trap cleanup EXIT

[[ -x "$executable_path" ]] || {
  print -u2 "Release executable is missing: $executable_path"
  exit 1
}
[[ -d "$sparkle_framework_path" ]] || {
  print -u2 "Sparkle.framework is missing: $sparkle_framework_path"
  exit 1
}

install -d "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources" \
  "$staging_app/Contents/Frameworks"

# Validate Sparkle.framework before copying with ditto so unexpected special
# files (e.g., FIFOs) or unreadable entries fail closed instead of blocking.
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

# Sparkle is distributed as universal binaries while this application is built
# for one architecture (Apple Silicon, arm64). Keep only the slice the
# application can load, so the update machinery carries no foreign code.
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
[[ -d "$sparkle_xpc_downloader" ]] || {
  print -u2 "Sparkle helper is missing: $sparkle_xpc_downloader"
  exit 1
}
[[ -d "$sparkle_xpc_installer" ]] || {
  print -u2 "Sparkle helper is missing: $sparkle_xpc_installer"
  exit 1
}
[[ -d "$sparkle_updater" ]] || {
  print -u2 "Sparkle helper is missing: $sparkle_updater"
  exit 1
}
[[ -f "$sparkle_autoupdate" ]] || {
  print -u2 "Sparkle helper is missing: $sparkle_autoupdate"
  exit 1
}
sign_identity=${BUFER_SIGN_IDENTITY:--}
codesign --force --sign "$sign_identity" --timestamp=none --options runtime "$sparkle_xpc_downloader"
codesign --force --sign "$sign_identity" --timestamp=none --options runtime "$sparkle_xpc_installer"
codesign --force --sign "$sign_identity" --timestamp=none --options runtime "$sparkle_updater"
codesign --force --sign "$sign_identity" --timestamp=none --options runtime "$sparkle_autoupdate"
codesign --force --sign "$sign_identity" --timestamp=none "$staged_sparkle"

codesign --force --sign "$sign_identity" --timestamp=none "$staging_app"
codesign --verify --deep --strict --verbose=2 "$staging_app"

plutil -lint "$staging_app/Contents/Info.plist"
BUFER_SMOKE_STATIC_ONLY=1 "$repo_root/scripts/smoke-test-app.sh" "$staging_app"

install -d "$repo_root/dist"
rm -rf "$app_path"
mv "$staging_app" "$app_path"

print "Packaged $app_path"
