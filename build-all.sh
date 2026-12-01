#!/usr/bin/env bash
# Build every repo in dependency order and install the results into ~/.m2.
#
#   ./build-all.sh                  dev build: each repo at its own -SNAPSHOT version,
#                                   upstream deps resolved as RELEASES (~/.m2 or GitHub Packages)
#   ./build-all.sh --release 1.0.0  simulate what CI does on tag v1.0.0, but locally:
#                                   each repo is built AS 1.0.0 and installed into ~/.m2
#                                   (POMs are restored afterwards). Useful offline / no token.
#
# Maven uses .mvn/settings.xml (no company mirror) and .mvn/repository via .mvn/maven.config.
set -euo pipefail
cd "$(dirname "$0")"
# GitHub Packages needs a token even to download
export GH_PKG_TOKEN="${GH_PKG_TOKEN:-$(gh auth token)}"
RELEASE=""
[ "${1:-}" = "--release" ] && RELEASE="${2:?usage: --release <version>}"

for repo in $(grep -v '^#' repos.txt); do
  echo; echo "================ $repo ================"
  if [ -n "$RELEASE" ]; then
    mvn -B -q -f "$repo/pom.xml" versions:set -DnewVersion="$RELEASE"
    trap 'mvn -B -q -f "$repo/pom.xml" versions:revert' EXIT
    mvn -B -f "$repo/pom.xml" install
    mvn -B -q -f "$repo/pom.xml" versions:revert
    trap - EXIT
  else
    mvn -B -f "$repo/pom.xml" install
  fi
done
echo; echo "Done. Run the app with:  java -jar mrb-app/target/mrb-app-*-all.jar edwin"
