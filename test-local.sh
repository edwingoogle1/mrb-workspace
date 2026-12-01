#!/usr/bin/env bash
# End-to-end local test of the mrb-* workspace.
#
#   ./test-local.sh             update repos, build + unit-test everything from source,
#                               run the app, then download and run the latest RELEASED app
#   ./test-local.sh --no-pull   same, but don't git pull (test your local changes as they are)
#
# Checks:
#   1. prerequisites (java, mvn, gh login)
#   2. every repo builds and its unit tests pass (./build-all.sh)
#   3. the app built from source greets names correctly
#   4. the latest GitHub Release of mrb-app greets correctly and reports its own version
#   5. Maven downloaded only from Maven Central / GitHub Packages (no company registry)
#
# Exit code 0 = all checks passed.
set -uo pipefail
cd "$(dirname "$0")"
WS=$(pwd)

PULL=1
[ "${1:-}" = "--no-pull" ] && PULL=0

OWNER=edwingoogle1
OUT="$WS/target-test"            # logs and downloaded jars (git-ignored)
LOG="$OUT/build.log"
FAILS=0

# The expected greeting for each input name
NAMES=("mary-jane" "anne marie" "o'brien" "  eDWIN " "")
EXPECT=("Hello, Mary-Jane!" "Hello, Anne Marie!" "Hello, O'Brien!" "Hello, Edwin!" "Hello, World!")

ok()   { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAILS=$((FAILS + 1)); }
step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }

# check_greetings <jar> : run the app for each name and compare the banner line
check_greetings() {
  local jar=$1 i got
  for i in "${!NAMES[@]}"; do
    got=$(java -jar "$jar" "${NAMES[$i]}" | sed -n 2p | sed 's/^| //; s/ |$//')
    if [ "$got" = "${EXPECT[$i]}" ]; then ok "'${NAMES[$i]}' -> $got"
    else bad "'${NAMES[$i]}' -> '$got' (expected '${EXPECT[$i]}')"; fi
  done
}

mkdir -p "$OUT"

# ---------------------------------------------------------------------------
step "1. Prerequisites"
for cmd in java mvn gh git; do
  if command -v "$cmd" >/dev/null; then ok "$cmd found"; else bad "$cmd not installed"; fi
done
[ "$FAILS" -eq 0 ] || exit 1
if gh auth status >/dev/null 2>&1; then ok "gh is logged in"; else bad "run: gh auth login"; exit 1; fi
export GH_PKG_TOKEN="${GH_PKG_TOKEN:-$(gh auth token)}"
[ -f .mvn/settings.xml ] && [ -f .mvn/maven.config ] \
  && ok "workspace Maven settings present (.mvn/)" \
  || { bad ".mvn/settings.xml or .mvn/maven.config missing - run git pull"; exit 1; }

# ---------------------------------------------------------------------------
step "2. Update repos"
[ -d mrb-app ] || ./clone-all.sh
for r in $(grep -v '^#' repos.txt); do
  if [ "$PULL" -eq 0 ]; then
    ok "$r: not pulled (--no-pull), at $(git -C "$r" rev-parse --short HEAD)"
  elif [ -n "$(git -C "$r" status --porcelain)" ]; then
    ok "$r: has local changes, not pulled (testing them as they are)"
  elif git -C "$r" pull -q --ff-only 2>/dev/null; then
    ok "$r: up to date at $(git -C "$r" rev-parse --short HEAD) ($(git -C "$r" branch --show-current))"
  else
    bad "$r: git pull failed"
  fi
done

# ---------------------------------------------------------------------------
step "3. Build and unit-test every repo from source (log: $LOG)"
if ./build-all.sh > "$LOG" 2>&1; then
  ok "all repos built"
  grep -E '^\[INFO\] Tests run: [0-9]+, Failures: 0, Errors: 0' "$LOG" | grep -v ' -- in ' \
    | sed 's/^\[INFO\] /unit tests: /' | while read -r l; do ok "$l"; done
else
  bad "build failed - see the end of $LOG:"
  tail -20 "$LOG" | sed 's/^/        /'
fi

# ---------------------------------------------------------------------------
step "4. App built from source"
SRC_JAR=$(ls mrb-app/target/mrb-app-*-all.jar 2>/dev/null | head -1)
if [ -n "$SRC_JAR" ]; then
  check_greetings "$SRC_JAR"
  java -jar "$SRC_JAR" x | sed -n '/Built from/,$p' | sed 's/^/        /'
else
  bad "no mrb-app jar built"
fi

# ---------------------------------------------------------------------------
step "5. Latest RELEASED app from GitHub"
TAG=$(gh release view -R "$OWNER/mrb-app" --json tagName -q .tagName 2>/dev/null)
if [ -z "$TAG" ]; then
  bad "could not find a release of $OWNER/mrb-app"
elif gh release download "$TAG" -R "$OWNER/mrb-app" -p '*-all.jar' -D "$OUT/release" --clobber; then
  REL_JAR="$OUT/release/mrb-app-${TAG#v}-all.jar"
  ok "downloaded $TAG"
  check_greetings "$REL_JAR"
  reported=$(java -jar "$REL_JAR" x | awk '/mrb-app /{print $2}')
  [ "$reported" = "${TAG#v}" ] && ok "jar reports mrb-app $reported" \
                               || bad "jar reports mrb-app '$reported', expected ${TAG#v}"
  java -jar "$REL_JAR" x | sed -n '/Built from/,$p' | sed 's/^/        /'
else
  bad "download of $TAG failed"
fi

# ---------------------------------------------------------------------------
step "6. No company registry"
hosts=$(grep -oE '(Downloading|Downloaded) from [^:]+: https?://[^/]+' "$LOG" | grep -oE 'https?://[^/]+' | sort -u)
echo "$hosts" | sed '/^$/d; s/^/        Maven used: /'
other=$(echo "$hosts" | grep -vE '^https://(repo\.maven\.apache\.org|maven\.pkg\.github\.com)$' | sed '/^$/d')
if [ -z "$hosts" ]; then ok "nothing downloaded (all cached in .mvn/repository)"
elif [ -n "$other" ]; then bad "unexpected Maven hosts: $other"
else ok "only Maven Central and GitHub Packages"; fi

# ---------------------------------------------------------------------------
echo
if [ "$FAILS" -eq 0 ]; then printf '\033[32mALL CHECKS PASSED\033[0m\n'
else printf '\033[31m%d CHECK(S) FAILED\033[0m\n' "$FAILS"; fi
exit $((FAILS > 0))
