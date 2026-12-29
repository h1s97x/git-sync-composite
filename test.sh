#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SYNC="$ROOT/sync.sh"
WORK="$(mktemp -d)"

cleanup() {
  cd "$WORK/.." 2>/dev/null || true
  rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

export HOME="$WORK/home"
mkdir -p "$HOME"
# Isolate tests from host git configuration (e.g. fsmonitor daemons, autocrlf).
export GIT_CONFIG_NOSYSTEM=1

commit() {
  git -c commit.gpgsign=false -c user.name=test -c user.email=test@example.com commit "$@"
}

git init -q --bare "$WORK/origin.git"
git init -q "$WORK/seed"
cd "$WORK/seed" || exit 1
echo one > file.txt
git add file.txt
commit -qm init
git branch -M main
git tag v1.0.0
git remote add origin "$WORK/origin.git"
git push -q origin main --tags
git checkout -qb feature
echo two >> file.txt
commit -qam feature
git push -q origin feature
cd "$WORK" || exit 1

prepare_workspace() {
  cd "$WORK" || exit 1
  rm -rf "$WORK/work" "$WORK/target.git"
  git init -q "$WORK/work"
  git init -q --bare "$WORK/target.git"
  cd "$WORK/work" || exit 1
  git remote add origin "$WORK/origin.git"
  git fetch -q origin main
  git checkout -q -b main FETCH_HEAD
}

branches() {
  git --git-dir="$WORK/target.git" for-each-ref --format='%(refname:short)' refs/heads/ | sort | tr '\n' ' '
}

prepare_workspace
if ! GITHUB_ACTIONS=true PLUGIN_TARGET_URL="$WORK/target.git" PLUGIN_USERNAME=test PLUGIN_PASSWORD=dummy PLUGIN_PUSH_TAGS=true bash "$SYNC" > "$WORK/log1" 2>&1; then
  cat "$WORK/log1"
  exit 1
fi
[[ "$(branches)" == "feature main " ]] || { echo "FAIL: all branches -> $(branches)"; exit 1; }
if git --git-dir="$WORK/target.git" show-ref --verify --quiet refs/heads/HEAD; then
  echo "FAIL: target repository has a bogus refs/heads/HEAD branch"
  exit 1
fi
[[ -n "$(git --git-dir="$WORK/target.git" tag -l v1.0.0)" ]] || { echo "FAIL: tags"; exit 1; }
echo "PASS: full mirror (branches + tags, no HEAD branch)"

git --git-dir="$WORK/target.git" branch stale main
if ! GITHUB_ACTIONS=true PLUGIN_TARGET_URL="$WORK/target.git" PLUGIN_USERNAME=test PLUGIN_PASSWORD=dummy PLUGIN_PUSH_TAGS=true bash "$SYNC" > "$WORK/log_stale" 2>&1; then
  cat "$WORK/log_stale"
  exit 1
fi
[[ "$(branches)" == "feature main " ]] || { echo "FAIL: stale target branch not pruned -> $(branches)"; exit 1; }
echo "PASS: stale target branch pruned"

prepare_workspace
if ! GITHUB_ACTIONS=true PLUGIN_TARGET_URL="$WORK/target.git" PLUGIN_USERNAME=test PLUGIN_PASSWORD=dummy PLUGIN_BRANCH=main bash "$SYNC" > "$WORK/log2" 2>&1; then
  cat "$WORK/log2"
  exit 1
fi
[[ "$(branches)" == "main " ]] || { echo "FAIL: single branch -> $(branches)"; exit 1; }
echo "PASS: single branch"

if GITHUB_ACTIONS=true PLUGIN_TARGET_URL="$WORK/target.git" PLUGIN_USERNAME=test PLUGIN_PASSWORD=dummy PLUGIN_FORCE=yes bash "$SYNC" > "$WORK/log3" 2>&1; then
  echo "FAIL: invalid force was accepted"
  exit 1
fi
echo "PASS: invalid force rejected"

if GITHUB_ACTIONS=true PLUGIN_TARGET_URL="$WORK/target.git" PLUGIN_USERNAME=test PLUGIN_PASSWORD=dummy PLUGIN_SYNC_MODE=rebase bash "$SYNC" > "$WORK/log4" 2>&1; then
  echo "FAIL: rebase mode was accepted"
  exit 1
fi
echo "PASS: unsupported mode rejected"

prepare_workspace
if GITHUB_ACTIONS=true PLUGIN_TARGET_URL="$WORK/target.git" PLUGIN_USERNAME=test PLUGIN_PASSWORD=dummy \
  PLUGIN_FETCH_OPTIONS='--depth=1' bash "$SYNC" > "$WORK/log_shallow" 2>&1; then
  echo "FAIL: shallow repository was accepted"
  exit 1
fi
if ! grep -q 'full history required' "$WORK/log_shallow"; then
  cat "$WORK/log_shallow"
  echo "FAIL: shallow rejection did not mention full history"
  exit 1
fi
echo "PASS: shallow checkout rejected"

# LFS only on a non-checked-out branch: detection must inspect all refs.
git init -q --bare "$WORK/lfs-origin.git"
git init -q "$WORK/lfs-seed"
cd "$WORK/lfs-seed" || exit 1
git lfs install --local >/dev/null
git init -q "$WORK/lfs-work"
git init -q --bare "$WORK/lfs-target.git"
echo base > file.txt
git add file.txt
commit -qm init
git branch -M main
git remote add origin "$WORK/lfs-origin.git"
git push -q origin main
git checkout -qb feature
printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' > .gitattributes
printf 'lfs payload\n' > payload.bin
git add .gitattributes payload.bin
commit -qm add-lfs
git push -q origin feature

cd "$WORK/lfs-work" || exit 1
git remote add origin "$WORK/lfs-origin.git"
git fetch -q origin main
git checkout -q -b main FETCH_HEAD
if ! GITHUB_ACTIONS=true PLUGIN_TARGET_URL="$WORK/lfs-target.git" PLUGIN_USERNAME=test PLUGIN_PASSWORD=dummy bash "$SYNC" > "$WORK/log_lfs" 2>&1; then
  cat "$WORK/log_lfs"
  exit 1
fi
TARGET_BRANCHES="$(git --git-dir="$WORK/lfs-target.git" for-each-ref --format='%(refname:short)' refs/heads/ | sort | tr '\n' ' ')"
[[ "$TARGET_BRANCHES" == "feature main " ]] || { echo "FAIL: LFS mirror branches -> $TARGET_BRANCHES"; exit 1; }
LFS_OBJECTS="$(find "$WORK/lfs-target.git/lfs/objects" -type f 2>/dev/null | wc -l | tr -d ' ')"
[[ "$LFS_OBJECTS" -gt 0 ]] || { cat "$WORK/log_lfs"; echo "FAIL: LFS objects were not pushed to target"; exit 1; }
echo "PASS: LFS fetched from origin and pushed to target before branches"

echo "All composite tests passed"
