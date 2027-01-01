#!/bin/zsh

set -euo pipefail

release_repo_root=${0:A:h:h}
plist_buddy=/usr/libexec/PlistBuddy
info_plist_path="$release_repo_root/Sources/Bufer/Resources/Bufer-Info.plist"

fail() {
  print -u2 "$1"
  exit 1
}

# Leaves the result in REPLY. Strip before testing -L: a trailing slash makes the
# test follow the symlink.
strip_trailing_slashes() {
  local target=$1
  while [[ "$target" == */ && "$target" != "/" ]]; do
    target=${target%/}
  done
  REPLY=$target
}

[[ -x "$plist_buddy" ]] || fail "Required tool is missing: $plist_buddy"
[[ -f "$info_plist_path" && ! -L "$info_plist_path" ]] \
  || fail "Host Info.plist is missing: $info_plist_path"

display_version=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$info_plist_path")
canonical_version=$("$plist_buddy" -c "Print :CFBundleVersion" "$info_plist_path")
release_tag="v$canonical_version"

feed_url=$("$plist_buddy" -c "Print :SUFeedURL" "$info_plist_path")
public_ed_key=$("$plist_buddy" -c "Print :SUPublicEDKey" "$info_plist_path")

release_repository="xonika9/bufer-macos"
release_project_url="https://github.com/$release_repository"
download_url_prefix="$release_project_url/releases/download/$release_tag/"

# SHA-1 of the self-signed "Bufer Release" certificate. macOS ties the
# Accessibility grant to it, so changing it revokes the grant for every user.
release_certificate_sha1="F0ED347235BABE04BE4038131EF0A9A816978C41"
release_signing_requirement="identifier \"dev.gotacat.Bufer\" and certificate leaf = H\"$release_certificate_sha1\""

app_path="$release_repo_root/dist/Bufer.app"
dmg_name="Bufer-$canonical_version.dmg"

set_release_paths() {
  release_dir=$1
  dmg_path="$release_dir/$dmg_name"
  appcast_path="$release_dir/appcast.xml"
  checksums_path="$release_dir/SHA256SUMS"
  release_notes_path="$release_dir/RELEASE_NOTES.md"
}
set_release_paths "${BUFER_RELEASE_DIR:-"$release_repo_root/dist/release"}"

sparkle_tools=${BUFER_SPARKLE_TOOLS_DIR:-"$release_repo_root/.build/artifacts/sparkle/Sparkle/bin"}
keychain_timeout_seconds=${BUFER_KEYCHAIN_TIMEOUT_SECONDS:-20}

require_command() {
  local tool=$1
  command -v "$tool" >/dev/null 2>&1 || fail "Required tool is missing: $tool"
}

require_sparkle_tools() {
  [[ -x "$sparkle_tools/generate_appcast" ]] || {
    print -u2 "Sparkle tools are missing: generate_appcast. Run 'swift build' first."
    exit 1
  }
  [[ -x "$sparkle_tools/sign_update" ]] || {
    print -u2 "Sparkle tools are missing: sign_update. Run 'swift build' first."
    exit 1
  }
}

run_with_timeout() {
  local seconds=$1
  local label=$2
  shift 2
  [[ "$seconds" =~ '^[1-9][0-9]*$' ]] || {
    print -u2 "Timeout for $label must be a positive integer number of seconds, got: $seconds"
    return 1
  }
  (( $# > 0 )) || {
    print -u2 "Timed out operation requires a command for $label"
    return 1
  }
  require_command python3
  python3 - "$seconds" "$label" "$@" <<'PY'
import os
import signal
import subprocess
import sys
import time

seconds = int(sys.argv[1])
label = sys.argv[2]
command = sys.argv[3:]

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
    process = subprocess.Popen(command, start_new_session=True)
except OSError as error:
    print(f"Could not run {label}: {error}", file=sys.stderr)
    sys.exit(127)

try:
    status = process.wait(timeout=seconds)
except subprocess.TimeoutExpired:
    terminate_group()
    print(
        f"Timed out waiting for {label} after {seconds}s "
        "(macOS Keychain may be waiting for interactive approval)",
        file=sys.stderr,
    )
    sys.exit(124)
except KeyboardInterrupt:
    terminate_group()
    sys.exit(130)

if status < 0:
    sys.exit(128 + (-status))
sys.exit(status)
PY
}

is_valid_calendar_date() {
  local year=$(( 2000 + 10#$1 ))
  local month=$(( 10#$2 ))
  local day=$(( 10#$3 ))
  (( month >= 1 && month <= 12 && day >= 1 )) || return 1
  local max_day
  case $month in
    1|3|5|7|8|10|12) max_day=31 ;;
    4|6|9|11) max_day=30 ;;
    2)
      if (( (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 )); then
        max_day=29
      else
        max_day=28
      fi
      ;;
  esac
  (( day <= max_day ))
}

calendar_version_pattern='^([0-9]{2})\.([1-9][0-9]?)\.([1-9][0-9]?)\.([1-9][0-9]*)$'

is_valid_calendar_version() {
  local version=$1
  local -a match mbegin mend
  [[ "$version" =~ $calendar_version_pattern ]] || return 1
  is_valid_calendar_date "${(@)match[1,3]}"
}

calendar_version_gt() {
  local -a left right
  left=(${(s:.:)1})
  right=(${(s:.:)2})
  local i
  for i in 1 2 3 4; do
    if (( 10#${left[i]} != 10#${right[i]} )); then
      (( 10#${left[i]} > 10#${right[i]} ))
      return
    fi
  done
  return 1
}

highest_calendar_version_tag() {
  local repo_root=${1:-$release_repo_root}
  local tags
  tags=$(git -C "$repo_root" tag --list 2>/dev/null) || {
    print -u2 "Could not list git tags in $repo_root"
    return 1
  }
  local highest_version=""
  local tag version
  for tag in ${(f)tags}; do
    [[ "$tag" == v* ]] || continue
    version=${tag#v}
    is_valid_calendar_version "$version" || continue
    if [[ -z "$highest_version" ]] || calendar_version_gt "$version" "$highest_version"; then
      highest_version=$version
    fi
  done
  [[ -n "$highest_version" ]] && print -r -- "v$highest_version"
  return 0
}

require_calendar_version() {
  local -a match mbegin mend
  [[ "$canonical_version" =~ $calendar_version_pattern ]] || {
    print -u2 "CFBundleVersion must be a YY.M.D.N version, got: $canonical_version"
    exit 1
  }
  is_valid_calendar_date "${(@)match[1,3]}" || {
    print -u2 "CFBundleVersion does not carry a valid date: $canonical_version"
    exit 1
  }
  release_date=$(printf '20%s-%02d-%02d' "${(@)match[1,3]}")
}

require_matching_host_version() {
  [[ "$display_version" == "$canonical_version" ]] || fail "CFBundleShortVersionString $display_version and CFBundleVersion $canonical_version disagree in Bufer-Info.plist"
}

require_strictly_increasing_version() {
  local version=${1:-$canonical_version}
  local repo_root=${2:-$release_repo_root}
  is_valid_calendar_version "$version" || {
    print -u2 "Version must be a valid YY.M.D.N calendar version, got: $version"
    return 1
  }
  local target_tag="v$version"
  local tag_check_status=0
  git -C "$repo_root" show-ref --verify --quiet "refs/tags/$target_tag" 2>/dev/null || tag_check_status=$?
  if (( tag_check_status == 0 )); then
    print -u2 "Release tag $target_tag already exists; bump to a strictly newer version"
    return 1
  elif (( tag_check_status != 1 )); then
    print -u2 "Could not inspect git tags in $repo_root"
    return 1
  fi

  local highest_tag
  highest_tag=$(highest_calendar_version_tag "$repo_root") || return 1
  if [[ -n "$highest_tag" ]]; then
    local highest_version=${highest_tag#v}
    if ! calendar_version_gt "$version" "$highest_version"; then
      print -u2 "Version $version must be strictly greater than existing release tag $highest_tag"
      return 1
    fi
  fi
}

require_packaged_app_version() {
  local target_app=${1:-"$app_path"}
  local host_plist="$target_app/Contents/Info.plist"

  [[ -d "$target_app" ]] || fail "Application bundle is missing. Run scripts/package-app.sh first."
  [[ -f "$host_plist" ]] || fail "Packaged host Info.plist is missing: $host_plist"

  local host_short host_build
  host_short=$("$plist_buddy" -c "Print :CFBundleShortVersionString" "$host_plist" 2>/dev/null) \
    || fail "Packaged host Info.plist is missing CFBundleShortVersionString"
  host_build=$("$plist_buddy" -c "Print :CFBundleVersion" "$host_plist" 2>/dev/null) \
    || fail "Packaged host Info.plist is missing CFBundleVersion"

  [[ "$host_short" == "$display_version" ]] \
    || fail "Packaged host CFBundleShortVersionString $host_short does not match $display_version. Run scripts/package-app.sh first."
  [[ "$host_build" == "$canonical_version" ]] \
    || fail "Packaged host CFBundleVersion $host_build does not match $canonical_version. Run scripts/package-app.sh first."
}

require_release_signature() {
  local target_app=${1:-"$app_path"}
  /usr/bin/codesign --verify --deep --strict -R="$release_signing_requirement" "$target_app" >/dev/null 2>&1 \
    || fail "Application is not signed with the Bufer Release certificate: $target_app. Run BUFER_SIGN_IDENTITY=$release_certificate_sha1 scripts/package-app.sh first."
}

extract_release_notes() {
  [[ -n "${release_date:-}" ]] || require_calendar_version
  local changelog_path="$release_repo_root/CHANGELOG.md"
  [[ -f "$changelog_path" ]] || {
    print -u2 "CHANGELOG.md is missing"
    return 1
  }
  local heading="## $canonical_version — $release_date"
  local notes
  notes=$(awk -v version="$canonical_version" -v heading="$heading" '
    BEGIN { prefix = "## " version }
    {
      sub(/\r$/, "")
      lines[NR] = $0
      if (substr($0, 1, length(prefix)) == prefix &&
          (length($0) == length(prefix) || substr($0, length(prefix) + 1, 1) == " ")) {
        count++
        if (count == 1) start = NR
      }
    }
    END {
      if (count == 0) {
        printf "CHANGELOG.md has no section '\''%s'\''\n", heading > "/dev/stderr"
        exit 1
      }
      if (count > 1) {
        printf "CHANGELOG.md has duplicate sections for %s\n", version > "/dev/stderr"
        exit 1
      }
      if (lines[start] != heading) {
        printf "CHANGELOG.md has no section '\''%s'\''\n", heading > "/dev/stderr"
        exit 1
      }
      in_comment = 0
      has_content = 0
      for (i = start + 1; i <= NR; i++) {
        if (lines[i] ~ /^## /) break
        print lines[i]
        line = lines[i]
        visible = ""
        while (length(line) > 0) {
          if (in_comment) {
            close_idx = index(line, "-->")
            if (close_idx == 0) {
              line = ""
            } else {
              line = substr(line, close_idx + 3)
              in_comment = 0
            }
          } else {
            open_idx = index(line, "<!--")
            if (open_idx == 0) {
              visible = visible line
              line = ""
            } else {
              visible = visible substr(line, 1, open_idx - 1)
              line = substr(line, open_idx + 4)
              in_comment = 1
            }
          }
        }
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", visible)
        if (visible != "" && visible !~ /^###+([[:space:]]|$)/) {
          has_content = 1
        }
      }
      if (!has_content) {
        printf "CHANGELOG.md section for %s is empty\n", version > "/dev/stderr"
        exit 1
      }
    }
  ' "$changelog_path") || return 1
  print -r -- "$notes"
}
