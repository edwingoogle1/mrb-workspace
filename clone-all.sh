#!/usr/bin/env bash
# Clone (or update) every component repo listed in repos.txt next to this script.
set -euo pipefail
cd "$(dirname "$0")"
OWNER="${GITHUB_OWNER:-edwingoogle1}"
for repo in $(grep -v '^#' repos.txt); do
  if [ -d "$repo/.git" ]; then
    echo "== updating $repo"; git -C "$repo" pull --ff-only
  else
    echo "== cloning $repo"; git clone "https://github.com/$OWNER/$repo.git"
  fi
done
