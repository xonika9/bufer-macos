#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

require_command ditto
require_command hdiutil
require_calendar_version
require_matching_host_version
require_packaged_app_version "$app_path"
BUFER_SMOKE_STATIC_ONLY=1 "$release_repo_root/scripts/smoke-test-app.sh" "$app_path"

release_dir_check=$release_dir
while [[ "$release_dir_check" == */ && "$release_dir_check" != "/" ]]; do
  release_dir_check=${release_dir_check%/}
done
[[ -n "$release_dir_check" ]] || release_dir_check=/
if [[ -L "$release_dir_check" ]]; then
  fail "Refusing to write disk image into symlinked release directory: $release_dir"
fi
if [[ -e "$release_dir_check" && ! -d "$release_dir_check" ]]; then
  fail "Refusing to write disk image into non-directory release path: $release_dir"
fi
if [[ -L "$dmg_path" ]]; then
  fail "Refusing to overwrite symlinked disk image path: $dmg_path"
fi
if [[ -e "$dmg_path" && ! -f "$dmg_path" ]]; then
  fail "Refusing to overwrite non-file disk image path: $dmg_path"
fi

staging_root=$(mktemp -d "${TMPDIR:-/tmp}/bufer-dmg.XXXXXX")
cleanup() {
  rm -rf "$staging_root"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

content_dir="$staging_root/content"
staged_dmg="$staging_root/$dmg_name"
install -d "$content_dir"

# ditto keeps symlinks and code signatures inside the bundle intact.
ditto "$app_path" "$content_dir/Bufer.app"
ln -s /Applications "$content_dir/Applications"

# ULMO is the LZMA-compressed UDIF format: the image stays a plain mountable
# volume, but compresses noticeably better than UDZO's zlib. LZMA images mount
# on macOS 10.15 and newer; the application itself already requires macOS 26.
hdiutil_max_attempts=3
hdiutil_attempt=1
while true; do
  rm -f "$staged_dmg"
  hdiutil_status=0
  hdiutil_output=$(hdiutil create \
    -volname "Bufer $display_version" \
    -srcfolder "$content_dir" \
    -fs HFS+ \
    -format ULMO \
    -quiet \
    "$staged_dmg" 2>&1) || hdiutil_status=$?
  if (( hdiutil_status == 0 )); then
    break
  fi
  if (( hdiutil_attempt < hdiutil_max_attempts )) && print -r -- "$hdiutil_output" | grep -iq 'resource busy'; then
    print -u2 "hdiutil create hit transient Resource busy (attempt $hdiutil_attempt/$hdiutil_max_attempts); retrying..."
    hdiutil_attempt=$(( hdiutil_attempt + 1 ))
    sleep 1
    continue
  fi
  [[ -z "$hdiutil_output" ]] || print -u2 -r -- "$hdiutil_output"
  exit "$hdiutil_status"
done

hdiutil verify -quiet "$staged_dmg"

install -d "$release_dir"
if [[ -L "$dmg_path" ]]; then
  fail "Refusing to overwrite symlinked disk image path: $dmg_path"
fi
if [[ -e "$dmg_path" && ! -f "$dmg_path" ]]; then
  fail "Refusing to overwrite non-file disk image path: $dmg_path"
fi
mv -f "$staged_dmg" "$dmg_path"

print "Built $dmg_path"
