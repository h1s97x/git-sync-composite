# Git Sync (Composite)

一个轻量的 Git 仓库镜像 Action：直接在 GitHub Actions runner 上执行 git 命令完成同步，无需构建或拉取 Docker 镜像，启动快、改完打 tag 即生效。

本项目由 `h1s97x` 独立维护，采用 MIT 协议发布。

## 功能特点

- 只依赖 runner 自带的 git / git-lfs，没有镜像构建与分发环节
- HTTPS 认证，凭据按完整目标仓库 URL 限定作用域并仅注入目标命令、不落盘
- 全分支与标签镜像（`--prune` 清理目标端过期分支，不产生 `HEAD` 分支），或只同步指定分支
- 支持强制推送、Git LFS 自动检测（先拉取 LFS 对象再推分支，失败非零退出）
- 非敏感 git 配置通过环境变量注入，不修改 runner 全局配置；凭据仅通过命令行 `-c` 传给目标命令
- 自带离线回归测试

## 快速开始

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
    if: github.actor != 'git-sync-bot'   # 避免与反向同步形成循环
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

把示例中的目标仓库地址和账号换成你自己的。`dependabot` 创建的分支还需要配置 [Dependabot Secrets](https://docs.github.com/en/code-security/dependabot/troubleshooting-dependabot/troubleshooting-dependabot-on-github-actions#accessing-secrets)。

发布到 Marketplace：推送 `v0.0.1` 这类版本 tag，创建 Release 时勾选 "Publish to GitHub Marketplace"（`action.yml` 位于仓库根目录，已满足要求）。

## 参数说明

| 参数名 | 必填 | 默认值 | 说明 |
| --- | --- | --- | --- |
| target_url | 是 | - | 目标仓库 URL，HTTPS 目标须使用 `https://` 格式 |
| username | 否* | - | HTTPS 认证用户名（*HTTPS 目标必填） |
| password | 否* | - | 密码或访问令牌，务必使用 CI Secret（*HTTPS 目标必填） |
| branch | 否 | - | 指定后只推这个分支 |
| force | 否 | false | 强制推送，只接受 `true` / `false` |
| push_tags | 否 | false | 是否推送标签 |
| fetch_options | 否 | - | 传给 `git fetch` 的额外选项（必须保留完整历史，不要传 `--depth`） |
| lfs | 否 | auto | Git LFS 处理：`auto`（按所有 ref 的 `.gitattributes` 检测）、`true` 或 `false` |
| git_user | 否 | Git Sync | 提交者名 |
| git_email | 否 | git-sync@users.noreply.github.com | 提交者邮箱 |

## 实现要点

- `actions/checkout` 默认只取触发分支，脚本先执行 `git fetch origin --prune '+refs/heads/*:refs/remotes/origin/*'`（开启 `push_tags` 时再拉取标签）。所有 fetch 完成后删除 `refs/remotes/origin/*` 下的符号引用（包括 `refs/remotes/origin/HEAD`）并用 `git for-each-ref` 枚举、校验真实分支，再以 `--prune` 推送，避免 `HEAD` 被推成目标分支，同时删除目标端已不存在的过期分支。
- 浅克隆无法可靠镜像全部分支历史，脚本会检测 `git rev-parse --is-shallow-repository` 并报错 `full history required`，因此 `fetch_options` 不要传 `--depth`。
- 凭据仅通过命令行 `git -c http.<完整目标仓库URL>.extraheader=...` 传给目标仓的 push / lfs 命令，不写入 git 配置，也不使用 host 级 `GIT_CONFIG_*`；origin 的 fetch 命令不携带该 header。实际发送范围取决于目标 URL 路径匹配；如需更严格的隔离，请确保 runner 上没有额外的全局 credential helper。
- 非敏感的 `user.name`、`user.email`、`safe.directory` 通过 `GIT_CONFIG_*` 环境变量注入，不写 `~/.gitconfig`。
- LFS 默认按所有 ref 的 `.gitattributes` 检测；启用后先 `git lfs fetch --all origin`，再 `git lfs push --all target <refs...>`（显式带上所有真实 ref，覆盖只在远端分支上的 LFS 对象），最后推送分支。缺少 git-lfs 或任一 LFS 步骤失败都会以非零状态退出。
- 未知 `sync_mode`、非布尔参数、找不到的分支、浅仓都会以非零状态退出，不会静默「假成功」。

## 本地测试

```bash
bash test.sh
```

无需 Docker 与网络。测试用临时裸仓库模拟单分支 checkout 场景，覆盖全分支与标签镜像（含目标仓无 `HEAD` 分支）、目标端过期分支 `--prune`、指定分支、非法参数拒绝、浅仓拒绝、跨分支 LFS 检测与对象推送。

## 限制

- 仅支持 HTTPS 认证的 `push` 模式，本仓库不实现 SSH、`rebase`、`pull`
- 必须提供完整历史（浅仓会被拒绝），`fetch_options` 不要使用 `--depth`
- 仓库使用 LFS 时必须安装 `git-lfs`，否则同步失败
- 需要 `bash`，建议使用 Linux runner
- 依赖 runner 预装的 git / git-lfs 版本

## License

[MIT License](LICENSE) — 保留原始版权声明，并追加本项目维护者 `h1s97x` 的版权声明。
