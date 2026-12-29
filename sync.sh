#!/usr/bin/env bash
set -euo pipefail

fail() {
  echo "::error::$*" >&2
  exit 1
}

USERNAME="${PLUGIN_USERNAME:-}"
BRANCH="${PLUGIN_BRANCH:-}"
FORCE="${PLUGIN_FORCE:-false}"
PUSH_TAGS="${PLUGIN_PUSH_TAGS:-false}"
FETCH_OPTIONS="${PLUGIN_FETCH_OPTIONS:-}"
LFS="${PLUGIN_LFS:-auto}"
GIT_USER="${PLUGIN_GIT_USER:-Git Sync}"
GIT_EMAIL="${PLUGIN_GIT_EMAIL:-git-sync@users.noreply.github.com}"
MODE="${PLUGIN_SYNC_MODE:-push}"
AUTH_TYPE="${PLUGIN_AUTH_TYPE:-https}"
TARGET_URL="${PLUGIN_TARGET_URL:-}"

[[ -n "$TARGET_URL" ]] || fail "target_url is required"
[[ "$MODE" == "push" ]] || fail "composite action supports sync_mode=push only; use the Docker action for rebase/pull"
[[ "$AUTH_TYPE" == "https" ]] || fail "composite action supports https auth only; use the Docker action for ssh"
[[ "$BRANCH" != "HEAD" ]] || fail "branch must not be HEAD"
case "$FORCE" in true|false) ;; *) fail "force must be true or false" ;; esac
case "$PUSH_TAGS" in true|false) ;; *) fail "push_tags must be true or false" ;; esac
case "$LFS" in auto|true|false) ;; *) fail "lfs must be auto, true or false" ;; esac

config_add() {
  local key="$1" value="$2" idx="$GIT_CONFIG_COUNT"
  export "GIT_CONFIG_KEY_${idx}=$key"
  export "GIT_CONFIG_VALUE_${idx}=$value"
  GIT_CONFIG_COUNT=$((idx + 1))
  export GIT_CONFIG_COUNT
}

GIT_CONFIG_COUNT="${GIT_CONFIG_COUNT:-0}"
export GIT_CONFIG_COUNT
config_add "user.name" "$GIT_USER"
config_add "user.email" "$GIT_EMAIL"
config_add "safe.directory" "$(pwd)"

FETCH_ARGS=()
if [[ -n "$FETCH_OPTIONS" ]]; then
  read -r -a FETCH_ARGS <<< "$FETCH_OPTIONS"
fi

# Target-only auth: scoped to the full target repository URL and passed only to target commands.
TARGET_AUTH_CONFIG=()
if [[ "$TARGET_URL" =~ ^https://([^/]+)/(.+)$ ]]; then
  PASSWORD="${PLUGIN_PASSWORD:-}"
  [[ -n "$USERNAME" && -n "$PASSWORD" ]] || fail "username and password are required for HTTPS targets"
  echo "::add-mask::${PASSWORD}"
  AUTH="$(printf '%s:%s' "$USERNAME" "$PASSWORD" | base64 | tr -d '\n')"
  echo "::add-mask::${AUTH}"
  TARGET_AUTH_CONFIG=(-c "http.${TARGET_URL}.extraheader=AUTHORIZATION: basic ${AUTH}")
else
  echo "::notice::Non-HTTPS target: no credentials injected; the runner must already have access"
fi

target_git() {
  if [[ "${#TARGET_AUTH_CONFIG[@]}" -gt 0 ]]; then
    git "${TARGET_AUTH_CONFIG[@]}" "$@"
  else
    git "$@"
  fi
}

git remote add target "$TARGET_URL" 2>/dev/null || git remote set-url target "$TARGET_URL"

echo "Fetching all branches from origin..."
git fetch origin --prune "${FETCH_ARGS[@]}" '+refs/heads/*:refs/remotes/origin/*'

if [[ "$PUSH_TAGS" == "true" ]]; then
  git fetch origin --tags --force "${FETCH_ARGS[@]}"
fi

# Fetching tags may recreate refs/remotes/origin/HEAD, so clean up all symbolic
# refs only after every fetch has completed.
remove_origin_symrefs() {
  local symref ref
  while IFS=$'\t' read -r ref symref; do
    [[ -n "$symref" ]] || continue
    if ! git symbolic-ref --delete "$ref" 2>/dev/null; then
      git update-ref -d --no-deref "$ref" 2>/dev/null || true
    fi
    echo "Removed symbolic ref $ref"
  done < <(git for-each-ref --format='%(refname)%09%(symref)' refs/remotes/origin)

  # Normally refs/remotes/origin/HEAD is a symref; drop a direct one too if present.
  git update-ref -d --no-deref refs/remotes/origin/HEAD 2>/dev/null || true
}
remove_origin_symrefs

if [[ -n "$(git for-each-ref --format='%(refname:lstrip=2)' refs/remotes/origin/HEAD)" ]]; then
  fail "refs/remotes/origin/HEAD still exists after cleanup; refusing to mirror HEAD as a branch"
fi

if [[ "$(git rev-parse --is-shallow-repository 2>/dev/null || echo false)" == "true" ]]; then
  fail "Repository is shallow; full history required for mirroring. Use fetch-depth: 0 and do not pass --depth in fetch_options."
fi

ORIGIN_REFS=()
while IFS= read -r ref; do
  [[ -n "$ref" ]] || continue
  [[ "$ref" == "origin/HEAD" ]] && continue
  ORIGIN_REFS+=("$ref")
done < <(git for-each-ref --format='%(refname:lstrip=2)' refs/remotes/origin)

REAL_BRANCHES=()
for ref in "${ORIGIN_REFS[@]}"; do
  REAL_BRANCHES+=("${ref#origin/}")
done

if [[ -z "$BRANCH" && "${#REAL_BRANCHES[@]}" -eq 0 ]]; then
  fail "No branches found on origin"
fi

repo_uses_lfs() {
  local ref

  while IFS= read -r ref; do
    [[ -n "$ref" ]] || continue
    if git grep -I -q -e '^[[:space:]]*[^#].*filter[[:space:]]*=[[:space:]]*lfs' \
      "$ref" -- ':(glob)**/.gitattributes' 2>/dev/null; then
      return 0
    fi
  done < <(git for-each-ref --format='%(refname)%09%(symref)' refs/remotes/origin refs/heads refs/tags | awk -F'\t' '$2 == "" { print $1 }')

  if git grep -I -q -e '^[[:space:]]*[^#].*filter[[:space:]]*=[[:space:]]*lfs' \
    HEAD -- ':(glob)**/.gitattributes' 2>/dev/null; then
    return 0
  fi

  return 1
}

USE_LFS=false
if [[ "$LFS" == "true" ]]; then
  USE_LFS=true
elif [[ "$LFS" == "auto" ]] && repo_uses_lfs; then
  USE_LFS=true
fi

if [[ "$USE_LFS" == "true" ]]; then
  if ! git lfs version >/dev/null 2>&1; then
    fail "Git LFS is required for this repository but git-lfs is not installed"
  fi
  git remote get-url origin >/dev/null 2>&1 || fail "origin remote is required to fetch LFS objects"
  echo "Fetching LFS objects from origin..."
  git lfs fetch --all origin || fail "failed to fetch LFS objects from origin"
  echo "Pushing LFS objects to target..."
  # Pass explicit refs: `git lfs push --all` alone ignores remote-tracking refs,
  # which matter when only a single branch was checked out in the worktree.
  LFS_PUSH_REFS=()
  while IFS=$'\t' read -r ref symref; do
    [[ -n "$ref" && -z "$symref" ]] || continue
    LFS_PUSH_REFS+=("$ref")
  done < <(git for-each-ref --format='%(refname)%09%(symref)' refs/remotes/origin refs/heads refs/tags)
  if [[ "${#LFS_PUSH_REFS[@]}" -gt 0 ]]; then
    target_git lfs push --all target "${LFS_PUSH_REFS[@]}" || fail "failed to push LFS objects"
  else
    target_git lfs push --all target || fail "failed to push LFS objects"
  fi
fi

FORCE_ARGS=()
if [[ "$FORCE" == "true" ]]; then
  FORCE_ARGS+=(--force)
fi

if [[ -n "$BRANCH" ]]; then
  if git show-ref --verify --quiet "refs/remotes/origin/${BRANCH}"; then
    if git symbolic-ref -q "refs/remotes/origin/${BRANCH}" >/dev/null 2>&1; then
      fail "branch $BRANCH resolves to a symbolic ref"
    fi
    SOURCE_REF="refs/remotes/origin/${BRANCH}:refs/heads/${BRANCH}"
  elif git show-ref --verify --quiet "refs/heads/${BRANCH}"; then
    SOURCE_REF="refs/heads/${BRANCH}"
  else
    fail "branch $BRANCH not found on origin"
  fi
  target_git push "${FORCE_ARGS[@]}" target "$SOURCE_REF"
else
  echo "Mirroring branches: ${REAL_BRANCHES[*]}"
  # All symbolic refs (notably origin/HEAD) are removed above, so this wildcard
  # only matches real branches. --prune removes stale target branches.
  target_git push "${FORCE_ARGS[@]}" --prune target 'refs/remotes/origin/*:refs/heads/*'
fi

if [[ "$PUSH_TAGS" == "true" ]]; then
  target_git push "${FORCE_ARGS[@]}" target --tags
fi

echo "Sync completed"
