#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"
require_sparkle_tools
require_command shasum
require_calendar_version
require_matching_host_version
require_strictly_increasing_version || exit 1

notes=$(extract_release_notes) || exit 1

normalize_release_dir() {
  local target=$1
  while [[ "$target" == */ && "$target" != "/" ]]; do
    target=${target%/}
  done
  REPLY=$target
}

normalize_release_dir "$release_dir"
release_dir=$REPLY

validate_release_directory() {
  local target=${1:-$release_dir}
  local check_protected=${2:-1}
  normalize_release_dir "$target"
  target=$REPLY
  if [[ -L "$target" ]]; then
    fail "Refusing to replace symlinked release directory: $target"
  fi
  if [[ -e "$target" && ! -d "$target" ]]; then
    fail "Refusing to replace non-directory release path: $target"
  fi
  [[ -e "$target" ]] || return 0

  local canonical_target=${target:A}
  if (( check_protected )); then
    local canonical_home=${HOME:A}
    local canonical_repo=${release_repo_root:A}
    if [[ -z "$canonical_target" \
      || "$canonical_target" == "/" \
      || "$canonical_target" == "$canonical_home" \
      || "$canonical_target" == "$canonical_repo" \
      || "$canonical_repo" == "$canonical_target"/* ]]; then
      fail "Refusing to replace protected directory: $target"
    fi
  fi

  local -a entries
  entries=("$canonical_target"/*(DN))
  local entry name
  for entry in "${entries[@]}"; do
    name=${entry:t}
    if [[ -L "$entry" || ! -f "$entry" ]]; then
      fail "Refusing to replace release directory containing non-file entry '$name': $target"
    fi
    if [[ "$name" == Bufer-*.dmg \
      || "$name" == "appcast.xml" \
      || "$name" == "SHA256SUMS" \
      || "$name" == "RELEASE_NOTES.md" \
      || "$name" == ".DS_Store" ]]; then
      continue
    fi
    fail "Refusing to replace release directory containing unrelated entry '$name': $target"
  done
}
validate_release_directory "$release_dir" 1

release_parent=${release_dir:h}
install -d "$release_parent"

staging_dir=$(mktemp -d "$release_parent/.release-staging.XXXXXX")
backup_root=
backup_dir=
swapped=0

cleanup() {
  if [[ -n "$staging_dir" && -e "$staging_dir" ]]; then
    rm -rf "$staging_dir"
  fi
  if (( ! swapped )) && [[ -n "$backup_dir" && -e "$backup_dir" && ! -e "$release_dir" ]]; then
    mv "$backup_dir" "$release_dir" || true
  fi
  if [[ -n "$backup_root" && -e "$backup_root" ]]; then
    if (( swapped )) || [[ ! -e "$backup_dir" ]]; then
      rm -rf "$backup_root"
    fi
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

staging_appcast_path="$staging_dir/appcast.xml"
staging_release_notes_path="$staging_dir/RELEASE_NOTES.md"
staging_sparkle_notes_path="$staging_dir/Bufer-$canonical_version.md"

BUFER_RELEASE_DIR="$staging_dir" "$release_repo_root/scripts/make-dmg.sh"

print -r -- "$notes" > "$staging_release_notes_path"
# Sparkle picks up release notes from a file named after the archive.
{
  print -r -- "## Bufer $display_version"
  print -r -- "$notes"
} > "$staging_sparkle_notes_path"

appcast_status=0
run_with_timeout "$keychain_timeout_seconds" "generate_appcast" \
  "$sparkle_tools/generate_appcast" \
  --download-url-prefix "$download_url_prefix" \
  --link "$release_project_url" \
  --full-release-notes-url "$release_project_url/blob/main/CHANGELOG.md" \
  --embed-release-notes \
  "$staging_dir" || appcast_status=$?
if (( appcast_status != 0 )); then
  exit "$appcast_status"
fi

[[ -f "$staging_appcast_path" ]] || {
  print -u2 "generate_appcast produced no appcast.xml"
  exit 1
}

rm -f "$staging_sparkle_notes_path"
rm -rf "$staging_dir/old_updates"

(
  cd "$staging_dir"
  shasum -a 256 "$dmg_name" appcast.xml > "SHA256SUMS"
)

"$release_repo_root/scripts/verify-release-artifacts.sh" --require-release-notes "$staging_dir"

if [[ -L "$release_dir" ]]; then
  fail "Refusing to replace symlinked release directory: $release_dir"
fi
if [[ -e "$release_dir" ]]; then
  backup_root=$(mktemp -d "$release_parent/.release-backup.XXXXXX")
  backup_dir="$backup_root/release"
  mv "$release_dir" "$backup_dir"
  if ! ( validate_release_directory "$backup_dir" 0 ); then
    mv "$backup_dir" "$release_dir" \
      || fail "Refusing to remove $backup_dir containing unexpected entries; could not restore to $release_dir"
    backup_dir=
    fail "Refusing to replace $release_dir because unexpected entries appeared during build"
  fi
  if ! mv "$staging_dir" "$release_dir"; then
    mv "$backup_dir" "$release_dir" \
      || fail "Failed to replace $release_dir and could not restore previous artifacts from $backup_dir"
    fail "Failed to replace $release_dir; restored previous artifacts"
  fi
  staging_dir=
  swapped=1
  rm -rf "$backup_root"
  backup_root=
  backup_dir=
else
  mv "$staging_dir" "$release_dir"
  staging_dir=
  swapped=1
fi

print "Release artifacts for $canonical_version are in $release_dir"
