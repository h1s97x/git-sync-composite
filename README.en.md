# Git Sync (Composite)

A lightweight Git repository mirroring Action. It runs git commands directly on the GitHub Actions runner, with no Docker image to build or pull: fast startup, and a new tag takes effect immediately.

Maintained independently by `h1s97x` and released under the MIT License.

## Features

- Only depends on the runner's git / git-lfs; no image build or distribution
- HTTPS auth with credentials scoped to the exact target repository URL and passed only to target commands; never written to disk
- Mirror all branches and tags (`--prune` removes stale target branches; no bogus `HEAD` branch), or a single branch
- Force push and Git LFS support (auto-detected, fetched before branch push; failures exit non-zero)
- Non-secret git config injected through environment variables; credentials passed only via per-command `-c`; the runner's global config stays untouched
- Self-contained offline regression tests

## Quick Start

```yaml
# .github/workflows/git-sync.yml
name: Mirror Repository
on:
  push:
    branches: ['**']
    tags: ['**']
  workflow_dispatch:

concurrency:
  group: git-sync
  cancel-in-progress: false

jobs:
  sync:
    if: github.actor != 'git-sync-bot'   # avoid a loop with a reverse sync
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
          lfs: true
      - uses: h1s97x/git-sync-composite@v0.0.1
        with:
          target_url: https://git.example.com/<org>/<repo>.git
          username: <your-username>
          password: ${{ secrets.GIT_SYNC_TOKEN }}
          push_tags: 'true'
```

Replace the target repository URL and account with your own. Branches created by `dependabot` additionally need [Dependabot Secrets](https://docs.github.com/en/code-security/dependabot/troubleshooting-dependabot/troubleshooting-dependabot-on-github-actions#accessing-secrets).

To publish on the Marketplace, push a version tag such as `v0.0.1` and check "Publish to GitHub Marketplace" when creating the Release (`action.yml` is already at the repository root).

## Parameters

| Parameter | Required | Default | Description |
| --- | --- | --- | --- |
| target_url | Yes | - | Target repository URL; HTTPS targets must use `https://` |
| username | No* | - | Username for HTTPS auth (*required for HTTPS targets) |
| password | No* | - | Password or access token, always pass a CI secret (*required for HTTPS targets) |
| branch | No | - | Push only this branch |
| force | No | false | Force push, accepts `true` / `false` only |
| push_tags | No | false | Push tags |
| fetch_options | No | - | Extra options for `git fetch` (full history is required; do not pass `--depth`) |
| lfs | No | auto | Git LFS handling: `auto` (detect from all refs' `.gitattributes`), `true`, or `false` |
| git_user | No | Git Sync | Git committer name |
| git_email | No | git-sync@users.noreply.github.com | Git committer email |

## How It Works

- `actions/checkout` only fetches the triggering branch, so the script first runs `git fetch origin --prune '+refs/heads/*:refs/remotes/origin/*'` (plus tags when `push_tags` is enabled). After every fetch it removes symbolic refs under `refs/remotes/origin/*` (including `refs/remotes/origin/HEAD`), enumerates and validates real branches with `git for-each-ref`, then pushes with `--prune` so `HEAD` is never mirrored as a branch and stale target branches are deleted.
- Shallow clones cannot mirror full branch history reliably; the script checks `git rev-parse --is-shallow-repository` and fails with `full history required`. Do not pass `--depth` in `fetch_options`.
- Credentials are passed only as a command-line `git -c http.<full-target-repo-URL>.extraheader=...` to target push / lfs commands. They are not written to git config, no host-level `GIT_CONFIG_*` is used, and origin fetch commands do not carry that header. Actual header matching is based on the full target URL path; for stricter isolation, ensure no extra global credential helper is active on the runner.
- Non-secret `user.name`, `user.email`, and `safe.directory` are injected through `GIT_CONFIG_*` environment variables; `~/.gitconfig` is never written.
- LFS is detected from `.gitattributes` across all refs. When enabled, the script runs `git lfs fetch --all origin`, then `git lfs push --all target <refs...>` (passing explicit real refs so LFS objects on remote-only branches are included), and only then pushes branches. Missing git-lfs or any LFS fetch/push failure exits non-zero.
- Unknown `sync_mode`, non-boolean flags, missing branches, and shallow repositories all exit non-zero instead of failing silently.

## Local Tests

```bash
bash test.sh
```

No Docker or network required. The suite builds temporary bare repositories to emulate a single-branch checkout and covers full branch/tag mirroring (with no target `HEAD` branch), stale target branch pruning, single-branch sync, invalid argument rejection, shallow checkout rejection, and cross-branch LFS detection/push.

## Limitations

- HTTPS `push` mode only; SSH, `rebase`, and `pull` are not implemented in this repository
- Full history is required; shallow repositories are rejected, so do not use `--depth` in `fetch_options`
- Repositories using LFS require `git-lfs`; otherwise sync fails
- Requires `bash`; Linux runners are recommended
- Depends on the git / git-lfs versions preinstalled on the runner

## License

[MIT License](LICENSE) — the original copyright notice is retained, with `h1s97x`'s copyright added as the maintainer.
