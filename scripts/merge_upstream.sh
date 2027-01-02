#!/usr/bin/env bash
set -euo pipefail

# 将上游同步到当前分支，并固定 CI、问题模板与鸿蒙分支文档为当前分支版本。
# 用法：bash scripts/merge_upstream.sh [upstream-ref]（默认 upstream/main）
cd "$(git rev-parse --show-toplevel)" || exit 1
UPSTREAM="${1:-upstream/main}"

if ! git rev-parse --verify --quiet "${UPSTREAM}^{commit}" >/dev/null; then
  printf '上游 ref 不存在：%s\n' "$UPSTREAM" >&2
  exit 1
fi

# .gitattributes 的 merge=ours 需要本地驱动；GitHub 网页端合并没有此配置。
git config merge.ours.name 'keep ours version'
git config merge.ours.driver true

# --no-commit 让干净合并与冲突合并在同一步清理锁定路径，不提前生成合并提交。
if ! git merge --no-commit --no-ff "$UPSTREAM"; then
  if [ ! -f "$(git rev-parse --git-path MERGE_HEAD)" ]; then
    printf '合并未启动，请检查工作区状态后重试。\n' >&2
    exit 1
  fi
  printf '合并 %s 存在冲突；已先固定锁定路径，请继续解决其余冲突。\n' "$UPSTREAM" >&2
fi

# merge=ours 只处理内容冲突，管不到删除/新增等 tree 级变化，
# 因此把这些路径整体恢复为 HEAD 版本：上游其它平台 CI、问题模板改动与
# 上游删除的存储指南都不会进入合并结果。
LOCKED_PATHS=(
  .github/workflows
  .github/actions/setup-flutter/action.yml
  .github/ISSUE_TEMPLATE
  .github/CONTRIBUTING.md
  docs/persistence-and-cache.md
)
git rm -rf --ignore-unmatch --quiet -- "${LOCKED_PATHS[@]}"
git checkout HEAD -- "${LOCKED_PATHS[@]}"

UNMERGED=$(git diff --name-only --diff-filter=U)
if [ -n "$UNMERGED" ]; then
  printf '仍有锁定路径之外的冲突，请解决后执行 git commit：\n%s\n' "$UNMERGED" >&2
  exit 1
fi

printf '锁定路径已固定为 HEAD 版本且无剩余冲突，请检查后执行 git commit。\n'
