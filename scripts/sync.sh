#!/usr/bin/env bash
set -euo pipefail

# 用法：
#   ./scripts/sync.sh --dry-run
#   ./scripts/sync.sh
#   SYNC_MODE=rebase ./scripts/sync.sh
#   UPSTREAM_URL=git@github.adrian9778:charmbracelet/crush.git ./scripts/sync.sh
#
# 安全边界：
#   upstream 只读，从不 push；所有写操作只落自己的 fork。
#   main 严格等于 upstream/main。
#   工作分支只处理 DOCS_BRANCH，保留其独有提交。
#   merge 模式不改写原提交，普通 push；rebase 模式改写历史，只用 force-with-lease。
#   未提交改动只 stash，不 commit、不 push；只还原本次脚本压入的那一条 stash。

UPSTREAM_REMOTE="${UPSTREAM_REMOTE:-upstream}"
UPSTREAM_URL="${UPSTREAM_URL:-git@github.adrian9778:charmbracelet/crush.git}"
MAIN_REMOTE="${MAIN_REMOTE:-origin}"
MAIN_BRANCH="${MAIN_BRANCH:-main}"
DOCS_BRANCH="${DOCS_BRANCH:-adrian}"
SYNC_MODE="${SYNC_MODE:-merge}"
CODEGRAPH_INDEX="${CODEGRAPH_INDEX:-auto}"
IGNORE_DIRS=(.codegraph .progress)

DRY_RUN=0
STASHED=0
STASH_SHA=""
BACKUP_BRANCH=""
RESTORE_FAILED=0

usage() {
  cat <<'EOF'
用法：./scripts/sync.sh [--dry-run] [-h|--help]

把 fork 的 main 对齐上游，再把工作分支对齐最新 main，并保留工作分支独有提交。

选项：
  --dry-run      只检查并打印计划，不改分支、远端、stash 或 .gitignore
  -h, --help     显示帮助

常用环境变量：
  SYNC_MODE=merge|rebase   默认 merge；rebase 会改写提交 SHA，需要强推
  DOCS_BRANCH=名称         工作分支，默认 adrian
  UPSTREAM_REMOTE=名称     上游远端名，默认 upstream
  UPSTREAM_URL=地址        上游地址；仅在 upstream 不存在时用于添加
  MAIN_REMOTE=名称         自己的 fork 远端名，默认 origin
  MAIN_BRANCH=名称         主分支名，默认 main
  CODEGRAPH_INDEX=auto|on|off  默认 auto；on 表示缺少 codegraph 时提前报错
EOF
}

log() { printf '[sync] %s\n' "$*"; }
warn() { printf '[sync] 警告：%s\n' "$*" >&2; }
die() { printf '[sync] 错误：%s\n' "$*" >&2; exit 1; }

run() {
  if (( DRY_RUN )); then
    log "(dry-run) $*"
  else
    log "$*"
    "$@"
  fi
}

cd_to_git_root() {
  local top script_dir script_root
  top="$(git rev-parse --show-toplevel 2>/dev/null)" || die "当前目录不在 git 仓库内"
  script_dir="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" \
    || die "无法定位脚本目录"
  script_root="$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "$script_root" && "$script_root" != "$top" ]]; then
    die "脚本位于 $script_root，但当前目录属于 $top；请进入目标仓库后再运行"
  fi
  cd "$top"
}

stash_workdir() {
  if [[ -z "$(git status --porcelain)" ]]; then
    STASHED=0
    return
  fi
  if (( DRY_RUN )); then
    log "(dry-run) git stash push --include-untracked ..."
    return
  fi
  local out
  out="$(git stash push --include-untracked -m "sync.sh auto-stash $(date '+%F %T')")" \
    || die "保存未提交改动失败"
  log "$out"
  STASH_SHA="$(git rev-parse 'stash@{0}' 2>/dev/null || true)"
  if [[ -z "$STASH_SHA" ]]; then
    die "stash 已创建，但未能记录 SHA；请先执行 git stash list 检查"
  fi
  STASHED=1
}

restore_one_stash() {
  (( STASHED )) || return 0
  if [[ -z "$STASH_SHA" ]]; then
    warn "未记录本次 stash 的 SHA，请手动执行 git stash list 检查"
    RESTORE_FAILED=1
    return 1
  fi
  local match="" ref sha
  while read -r ref sha; do
    if [[ "$sha" == "$STASH_SHA" ]]; then
      match="$ref"
      break
    fi
  done < <(git stash list --format='%gd %H')
  if [[ -z "$match" ]]; then
    warn "本次 stash 已不在栈中，请手动检查工作区"
    RESTORE_FAILED=1
    return 1
  fi
  if git stash apply --index "$match"; then
    git stash drop "$match" >/dev/null 2>&1 || warn "改动已还原，但删除 $match 失败，请手动检查"
    STASHED=0
    return 0
  fi
  warn "还原 $match 时发生冲突；改动仍完整保留在 $match，请手动处理，不要执行 git stash clear"
  RESTORE_FAILED=1
  return 1
}

cleanup_backup() {
  if [[ -n "$BACKUP_BRANCH" ]] && git show-ref --verify -q "refs/heads/$BACKUP_BRANCH"; then
    run git branch -D "$BACKUP_BRANCH"
  fi
}

restore_on_failure() {
  local rc=$?
  trap - EXIT
  warn "同步失败（退出码 $rc），正在恢复现场"

  git rebase --abort >/dev/null 2>&1 || true
  git merge --abort >/dev/null 2>&1 || true

  if [[ -n "$BACKUP_BRANCH" ]] && git show-ref --verify -q "refs/heads/$BACKUP_BRANCH"; then
    if git show-ref --verify -q "refs/heads/$DOCS_BRANCH"; then
      git checkout -f "$DOCS_BRANCH" >/dev/null 2>&1 || true
      git reset --hard "$BACKUP_BRANCH" >/dev/null 2>&1 || true
    else
      git branch "$DOCS_BRANCH" "$BACKUP_BRANCH" >/dev/null 2>&1 || true
      git checkout -f "$DOCS_BRANCH" >/dev/null 2>&1 || true
    fi
  else
    if ! git show-ref --verify -q "refs/heads/$DOCS_BRANCH"; then
      git branch "$DOCS_BRANCH" "$MAIN_BRANCH" >/dev/null 2>&1 || true
    fi
    git checkout -f "$DOCS_BRANCH" >/dev/null 2>&1 || true
    git reset --hard >/dev/null 2>&1 || true
  fi

  restore_one_stash || true

  if [[ -n "$BACKUP_BRANCH" ]]; then
    warn "$DOCS_BRANCH 已恢复到同步前状态；$BACKUP_BRANCH 已保留，确认后可执行 git branch -D $BACKUP_BRANCH"
  fi
  exit "$rc"
}

sync_main() {
  log "同步 main：严格对齐 $UPSTREAM_REMOTE/$MAIN_BRANCH"
  run git fetch --no-tags "$UPSTREAM_REMOTE" --prune
  run git fetch "$MAIN_REMOTE" --prune

  if git show-ref --verify -q "refs/heads/$MAIN_BRANCH"; then
    local local_main upstream_main ahead
    local_main="$(git rev-parse "$MAIN_BRANCH")"
    upstream_main="$(git rev-parse "$UPSTREAM_REMOTE/$MAIN_BRANCH")"
    if [[ "$local_main" == "$upstream_main" ]]; then
      log "本地 main 已与上游一致"
    else
      ahead="$(git rev-list --count "$UPSTREAM_REMOTE/$MAIN_BRANCH..$MAIN_BRANCH")"
      if [[ "$ahead" -gt 0 ]]; then
        warn "本地 main 有 $ahead 个独有提交，将被丢弃；必要时可通过 git reflog 找回"
      fi
      run git checkout "$MAIN_BRANCH"
      run git reset --hard "$UPSTREAM_REMOTE/$MAIN_BRANCH"
    fi
  else
    run git checkout -b "$MAIN_BRANCH" "$UPSTREAM_REMOTE/$MAIN_BRANCH"
  fi
  run git push --force-with-lease "$MAIN_REMOTE" "$MAIN_BRANCH"
}

sync_work() {
  log "同步工作分支：$DOCS_BRANCH"
  if ! git show-ref --verify -q "refs/heads/$DOCS_BRANCH"; then
    if git ls-remote --exit-code --heads "$MAIN_REMOTE" "$DOCS_BRANCH" >/dev/null 2>&1; then
      run git checkout -b "$DOCS_BRANCH" "$MAIN_REMOTE/$DOCS_BRANCH"
      run git branch --set-upstream-to="$MAIN_REMOTE/$DOCS_BRANCH" "$DOCS_BRANCH"
    else
      run git checkout -b "$DOCS_BRANCH"
      run git push -u "$MAIN_REMOTE" "$DOCS_BRANCH"
    fi
    return
  fi

  run git checkout "$DOCS_BRANCH"
  run git fetch "$MAIN_REMOTE" --prune

  if git ls-remote --exit-code --heads "$MAIN_REMOTE" "$DOCS_BRANCH" >/dev/null 2>&1; then
    [[ "$(git rev-parse "$DOCS_BRANCH")" == "$(git rev-parse "$MAIN_REMOTE/$DOCS_BRANCH")" ]] \
      || die "本地 $DOCS_BRANCH 与 $MAIN_REMOTE/$DOCS_BRANCH 不一致，请先手动处理"
  else
    run git push -u "$MAIN_REMOTE" "$DOCS_BRANCH"
  fi

  if [[ "$(git rev-parse "$MAIN_REMOTE/$DOCS_BRANCH")" == "$(git rev-parse "$MAIN_BRANCH")" ]]; then
    log "$DOCS_BRANCH 已与 main 一致"
    return
  fi

  local backup="${DOCS_BRANCH}-backup"
  if git show-ref --verify -q "refs/heads/$backup"; then
    die "$backup 已存在；请先检查并删除旧备份，避免覆盖回滚点"
  fi
  run git branch "$backup" "$DOCS_BRANCH"
  BACKUP_BRANCH="$backup"

  local base unique
  base="$(git merge-base "$DOCS_BRANCH" "$MAIN_BRANCH")"
  unique="$(git rev-list --count "$base..$DOCS_BRANCH")"

  if [[ "$unique" -eq 0 ]]; then
    log "$DOCS_BRANCH 没有独有提交，直接对齐 main"
    run git reset --hard "$MAIN_BRANCH"
  elif [[ "$SYNC_MODE" == "rebase" ]]; then
    log "$DOCS_BRANCH 有 $unique 个独有提交；rebase 会改写 SHA，完成后只用 force-with-lease 推送"
    run git rebase "$MAIN_BRANCH"
  else
    log "$DOCS_BRANCH 有 $unique 个独有提交；merge 保留原 SHA，并新增一个合并提交"
    if git merge-base --is-ancestor "$MAIN_BRANCH" "$DOCS_BRANCH"; then
      log "main 已包含在 $DOCS_BRANCH 中，无需再合并"
    else
      run git merge "$MAIN_BRANCH" --no-edit -m "merge: 同步 $MAIN_BRANCH 到 $DOCS_BRANCH"
    fi
  fi

  if [[ "$SYNC_MODE" == "rebase" && "$unique" -gt 0 ]]; then
    run git push --force-with-lease "$MAIN_REMOTE" "$DOCS_BRANCH"
  else
    run git push "$MAIN_REMOTE" "$DOCS_BRANCH"
  fi
  cleanup_backup
}

ensure_ignored() {
  local name="$1" cur p missing=0
  cur="$(git branch --show-current)"
  if [[ "$cur" == "$MAIN_BRANCH" ]]; then
    git check-ignore -q "$name/" 2>/dev/null \
      || warn "$name/ 未被 gitignore 覆盖；当前在 main，请到 $DOCS_BRANCH 添加 $name/"
    return
  fi

  local -a paths=()
  while IFS= read -r p; do
    paths+=("$p")
  done < <(find . -type d -name "$name" -not -path './.git/*' 2>/dev/null)
  if [[ ${#paths[@]} -eq 0 ]]; then
    paths=("$name")
  fi
  for p in "${paths[@]}"; do
    if ! git check-ignore -q "$p/" 2>/dev/null \
      || [[ -n "$(git ls-files --others --exclude-standard -- "$p")" ]]; then
      missing=1
    fi
  done
  (( missing == 0 )) && return 0

  p="${paths[0]}"
  [[ -e "$p" ]] || return 0
  printf '\n%s/\n' "$name" >> .gitignore
  warn "$name/ 未被 gitignore 覆盖，已追加到 $cur 的 .gitignore（未提交）"
}

finalize_codegraph() {
  [[ "$CODEGRAPH_INDEX" == "off" ]] && return 0
  local d
  for d in "${IGNORE_DIRS[@]}"; do
    ensure_ignored "$d"
  done
  if ! command -v codegraph >/dev/null 2>&1; then
    warn "PATH 上没有 codegraph，跳过索引更新"
    return 0
  fi
  if ! run codegraph status; then
    warn "读取 codegraph 状态失败，跳过索引更新"
    return 0
  fi
  if [[ -d .codegraph ]]; then
    if ! run codegraph sync; then
      warn "codegraph sync 失败；同步本身已完成，请稍后手动刷新"
    fi
  else
    if ! run codegraph init -y; then
      warn "codegraph init 失败；同步本身已完成，请稍后手动初始化"
    fi
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知选项：$1（使用 --help 查看用法）" ;;
  esac
done

[[ "$SYNC_MODE" == "merge" || "$SYNC_MODE" == "rebase" ]] || die "SYNC_MODE 只能是 merge 或 rebase"
[[ "$CODEGRAPH_INDEX" == "auto" || "$CODEGRAPH_INDEX" == "on" || "$CODEGRAPH_INDEX" == "off" ]] \
  || die "CODEGRAPH_INDEX 只能是 auto、on 或 off"
command -v git >/dev/null 2>&1 || die "未安装 git"
cd_to_git_root
[[ -n "$(git branch --show-current)" ]] || die "当前处于游离 HEAD，请先切换到分支"

if (( DRY_RUN )); then
  log "(dry-run) 当前分支：$(git branch --show-current)"
  log "(dry-run) 未提交改动：$(git status --porcelain | wc -l | tr -d ' ') 项"
  if git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
    log "(dry-run) 使用已有上游：$(git remote get-url "$UPSTREAM_REMOTE")"
  else
    [[ -n "$UPSTREAM_URL" ]] || die "未配置 $UPSTREAM_REMOTE，且 UPSTREAM_URL 为空"
    log "(dry-run) 将添加上游：$UPSTREAM_URL"
  fi
  log "(dry-run) 将把 $MAIN_BRANCH 严格对齐 $UPSTREAM_REMOTE/$MAIN_BRANCH，并推送到 $MAIN_REMOTE"
  log "(dry-run) 将在 $DOCS_BRANCH 上以 $SYNC_MODE 模式对齐 $MAIN_BRANCH，保留独有提交"
  log "(dry-run) 未提交改动只临时保存，完成后还原；不修改任何状态"
  exit 0
fi

if [[ "$CODEGRAPH_INDEX" == "on" ]] && ! command -v codegraph >/dev/null 2>&1; then
  die "CODEGRAPH_INDEX=on，但 PATH 上没有 codegraph"
fi
if ! git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
  [[ -n "$UPSTREAM_URL" ]] || die "未配置 $UPSTREAM_REMOTE，且 UPSTREAM_URL 为空"
  run git remote add "$UPSTREAM_REMOTE" "$UPSTREAM_URL"
fi

stash_workdir
trap restore_on_failure EXIT
sync_main
sync_work
trap - EXIT
restore_one_stash || true
finalize_codegraph

log "同步完成，当前分支：$(git branch --show-current)"
if (( RESTORE_FAILED )); then
  warn "代码同步已完成，但本次未提交改动未完全还原，请按上方提示手动处理"
  exit 1
fi
git status --short --branch
