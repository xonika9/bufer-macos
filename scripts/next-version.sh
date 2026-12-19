#!/bin/zsh

set -euo pipefail

source "${0:A:h}/release-metadata.sh"

today=$(TZ=Europe/Moscow date '+%y.%-m.%-d')
tags=$(git -C "$release_repo_root" tag --list "v$today.*")
last=0
for tag in ${(f)tags}; do
  number=${tag#"v$today."}
  [[ "$number" == [1-9]<-> || "$number" == [1-9] ]] || continue
  (( number > last )) && last=$number
done

candidate="$today.$(( last + 1 ))"
require_strictly_increasing_version "$candidate" "$release_repo_root" || exit 1
print "$candidate"
