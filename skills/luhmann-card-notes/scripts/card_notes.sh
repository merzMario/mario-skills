#!/bin/bash
# card_notes.sh — CLI for the Luhmann/Zettelkasten card-note skill.
#
# Human, once:
#   bash scripts/card_notes.sh --init
#
# Agent / daily use:
#   printf '%s' "笔记原文" | bash scripts/card_notes.sh write --title "一句话主旨"
#   bash scripts/card_notes.sh link --from "<新笔记路径>" --to "<已有笔记路径>"
#
# Config resolution — highest priority first:
#   1. process environment            VAULT_DIR=/x bash card_notes.sh write ...
#   2. <cwd>/.mario-skills/.env       project-level, shared by all mario skills
#   3. ~/.mario-skills/.env          user-level, shared by all mario skills
#   4. built-in defaults
#
# .mario-skills/.env is parsed, never sourced.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=card_env.sh
. "$SCRIPT_DIR/card_env.sh"

PY_SCRIPT="$SCRIPT_DIR/card_notes.py"

CMD=""
TITLE=""
FROM_NOTE=""
TO_NOTE=""
DRY_RUN="false"
AS_JSON="false"
INIT_REQUESTED="false"
INIT_TARGET="user"
DETECT_REQUESTED="false"
CONFIG_INFO="false"

print_help() {
  cat <<'EOF'
card_notes.sh — 卢曼卡片笔记（Zettelkasten）写入与双链工具

用法：
  printf '%s' "笔记内容" | bash scripts/card_notes.sh write --title "一句话主旨"
  bash scripts/card_notes.sh link --from "<笔记A>" --to "<笔记B>"
  bash scripts/card_notes.sh --config-info [--json]

写入（write）：
  --title <句子>   一句话主旨，直接作为 .md 文件名（脚本会清洗非法字符）
  笔记正文从 stdin 读入；文件写入 NOTES_DIR/ 下，自动添加 created 时间标签
  --dry-run        只预演，不落盘

双链（link）：
  --from <路径>    新笔记（vault 相对路径、NOTES_DIR 相对路径或绝对路径）
  --to <路径>      要关联的另一篇笔记；两条笔记都必须在 NOTES_DIR 内
  --dry-run        只预演，不改文件
  幂等：两边已有链接时返回 already_linked；写入前备份到状态目录

配置（人跑一次，不要在 LLM 调用里执行）：
  --init                 首次向导，写 ~/.mario-skills/.env
  --init --project       写 <cwd>/.mario-skills/.env
  --init --dry-run       预演向导，什么都不写
  --detect               列出本机 Obsidian vault

检查：
  --config-info          打印每个解析出的值、它来自哪一层、派生路径与搜索路径
  --config-info --json   同上，机读

退出码：
  0  成功
  1  运行期错误（文件已存在、写入/链接失败等）
  2  配置缺失、vault 不存在、参数错误
EOF
}

json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

ask() {
  # ask VAR "prompt" "default"
  local __var="$1" __prompt="$2" __default="$3" __reply=""
  printf '%s [%s] ' "$__prompt" "$__default" >&2
  if { : </dev/tty; } 2>/dev/null; then
    IFS= read -r __reply </dev/tty || __reply=""
  else
    IFS= read -r __reply || __reply=""
  fi
  [ -z "$__reply" ] && __reply="$__default"
  printf -v "$__var" '%s' "$__reply"
}

detect_obsidian_vaults() {
  local json
  for json in \
    "$HOME/Library/Application Support/obsidian/obsidian.json" \
    "$HOME/.config/obsidian/obsidian.json" \
    "${APPDATA:-}/obsidian/obsidian.json"; do
    [ -f "$json" ] || continue
    grep -oE '"path"[[:space:]]*:[[:space:]]*"[^"]*"' "$json" \
      | sed -E 's/.*"path"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/'
    return 0
  done
  return 1
}

cmd_detect() {
  local json="" j tmp count=0 p
  for j in \
    "$HOME/Library/Application Support/obsidian/obsidian.json" \
    "$HOME/.config/obsidian/obsidian.json" \
    "${APPDATA:-}/obsidian/obsidian.json"; do
    [ -f "$j" ] && { json="$j"; break; }
  done

  echo "Obsidian vault："
  if [ -z "$json" ]; then
    echo "  没找到 obsidian.json，请在 --init 时手动填路径"
  else
    tmp="$(mktemp -t card-detect-XXXXXX)"
    detect_obsidian_vaults > "$tmp" 2>/dev/null || true
    while IFS= read -r p; do
      [ -z "$p" ] && continue
      count=$((count + 1))
      if [ -d "$p" ]; then
        printf '  [%d] %s\n' "$count" "$p"
      else
        printf '  [%d] %s  (磁盘上不存在)\n' "$count" "$p"
      fi
    done < "$tmp"
    rm -f "$tmp"
    echo "  共 $count 个"
  fi
}

cmd_init() {
  local dry_run="${1:-false}" target="${2:-user}"
  local target_file w_vault w_notes w_state
  local tmp detected_n detected default_vault merged action notes_abs

  if [ "$target" = "project" ]; then
    target_file="$CARD_ENV_PROJECT_FILE"
  else
    target_file="$CARD_ENV_HOME_FILE"
  fi

  # Pre-fill from whatever is currently resolved, so a re-run shows live config.
  card_resolve_all
  w_vault="$VAULT_DIR"
  w_notes="$CARD_NOTES_DIR_VALUE"
  w_state="$CARD_STATE_DIR_ABS"

  detected_n=0
  detected=""
  tmp="$(mktemp -t card-init-XXXXXX)"
  detect_obsidian_vaults > "$tmp" 2>/dev/null || true
  detected_n="$(grep -c . "$tmp" 2>/dev/null || echo 0)"
  default_vault="$w_vault"
  if [ "$detected_n" = "1" ]; then
    detected="$(grep . "$tmp" | head -1)"
    default_vault="$detected"
  elif [ "$detected_n" -gt 1 ] 2>/dev/null; then
    echo "检测到多个 vault —— 输编号或直接粘路径：" >&2
    local n=0 p
    while IFS= read -r p; do
      [ -z "$p" ] && continue
      n=$((n + 1))
      printf '  [%d] %s\n' "$n" "$p" >&2
    done < "$tmp"
  fi
  rm -f "$tmp"

  echo "" >&2
  echo "luhmann-card-notes 配置 —— 写入 $target_file" >&2
  echo "" >&2

  ask w_vault "Vault 根目录" "$default_vault"
  ask w_notes "笔记目录（相对 vault 或绝对路径）" "$w_notes"
  ask w_state "状态目录（链接前备份）" "$w_state"

  w_vault="$(card_expand_tilde "$w_vault")"
  w_vault="$(card_strip_slash "$w_vault")"
  w_state="$(card_expand_tilde "$w_state")"
  w_state="$(card_strip_slash "$w_state")"
  case "$w_notes" in
    "~") w_notes="$HOME" ;;
    "~/"*) w_notes="$HOME/${w_notes#\~/}" ;;
  esac
  w_notes="$(card_strip_slash "$w_notes")"

  case "$w_notes" in
    /*) notes_abs="$w_notes" ;;
    *) notes_abs="$w_vault/$w_notes" ;;
  esac
  notes_abs="$(card_strip_slash "$notes_abs")"

  if [ "$dry_run" = "true" ]; then
    {
      echo "Would merge into $target_file:"
      printf 'VAULT_DIR=%s\n' "$w_vault"
      printf 'NOTES_DIR=%s\n' "$w_notes"
      printf 'NOTES_STATE_DIR=%s\n' "$w_state"
      echo "Would create/ensure: $notes_abs"
      echo
      echo "Nothing was changed."
    } >&2
    printf '{"ok":true,"action":"init_dry_run","path":"%s","keys":["VAULT_DIR","NOTES_DIR","NOTES_STATE_DIR"],"notes_dir":"%s"}\n' \
      "$(json_escape "$target_file")" "$(json_escape "$notes_abs")"
    return 0
  fi

  mkdir -p "$(dirname "$target_file")"
  [ -f "$target_file" ] && cp -p "$target_file" "$target_file.bak.$(date +%Y%m%d%H%M%S)"

  # Merged write: strip this skill's own keys, then append a fresh block.
  # Other skills' keys and user comments survive.
  merged="$(mktemp -t card-merge-XXXXXX)"
  if [ -f "$target_file" ]; then
    grep -vE '^(export[[:space:]]+)?(VAULT_DIR|NOTES_DIR|NOTES_STATE_DIR)=' \
      "$target_file" > "$merged"
  else
    printf '# mario-skills shared environment\n# Read by every skill. Never commit.\n\n' > "$merged"
  fi

  {
    printf '\n# --- luhmann-card-notes -------------------------------------------\n'
    printf 'VAULT_DIR=%s\n' "$w_vault"
    printf 'NOTES_DIR=%s\n' "$w_notes"
    printf 'NOTES_STATE_DIR=%s\n' "$w_state"
  } >> "$merged"

  action="config_written"
  if mv "$merged" "$target_file"; then
    chmod 600 "$target_file" 2>/dev/null
    mkdir -p "$notes_abs" "$w_state" 2>/dev/null
  else
    rm -f "$merged"
    action="config_write_failed"
  fi

  printf '{"ok":%s,"action":"%s","path":"%s","notes_dir":"%s","keys":["VAULT_DIR","NOTES_DIR","NOTES_STATE_DIR"],"note":"merged in place; other skills keys and your comments survive, and a .bak.<timestamp> copy of the previous file sits alongside"}\n' \
    "$([ "$action" = "config_written" ] && echo true || echo false)" \
    "$action" "$(json_escape "$target_file")" "$(json_escape "$notes_abs")"
  [ "$action" = "config_written" ] && return 0 || return 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    write|link)       CMD="$1"; shift ;;
    --title)          TITLE="${2:-}"; if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
    --title=*)        TITLE="${1#--title=}"; shift ;;
    --from)           FROM_NOTE="${2:-}"; if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
    --from=*)         FROM_NOTE="${1#--from=}"; shift ;;
    --to)             TO_NOTE="${2:-}"; if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
    --to=*)           TO_NOTE="${1#--to=}"; shift ;;
    --dry-run)        DRY_RUN="true"; shift ;;
    --json)           AS_JSON="true"; shift ;;
    --init)           INIT_REQUESTED="true"; shift ;;
    --project)        INIT_TARGET="project"; shift ;;
    --detect)         DETECT_REQUESTED="true"; shift ;;
    --config-info)    CONFIG_INFO="true"; shift ;;
    --help|-h)        print_help; exit 0 ;;
    --version|-V)     echo "card_notes.sh — part of luhmann-card-notes"; exit 0 ;;
    -*)               printf '{"ok":false,"error":"unknown_flag","value":"%s","hint":"see --help"}\n' "$(json_escape "$1")"; exit 2 ;;
    *)                printf '{"ok":false,"error":"unknown_arg","value":"%s","hint":"see --help"}\n' "$(json_escape "$1")"; exit 2 ;;
  esac
done

if [ "$INIT_REQUESTED" = "true" ]; then
  cmd_init "$DRY_RUN" "$INIT_TARGET"
  exit $?
fi

if [ "$DETECT_REQUESTED" = "true" ]; then
  card_resolve_all
  cmd_detect
  exit 0
fi

if [ "$CONFIG_INFO" = "true" ]; then
  card_config_info "$AS_JSON"
  rc=$?
  if [ $rc -ne 0 ] && [ "$AS_JSON" != "true" ]; then
    card_config_error_json
  fi
  exit $rc
fi

if [ -z "$CMD" ]; then
  printf '{"ok":false,"error":"cmd_required","hint":"pass write or link; see --help"}\n'
  exit 2
fi

if ! card_load_config; then
  card_config_error_json
  echo "" >&2
  echo "没有任何一层提供 VAULT_DIR。请用户先跑一次：" >&2
  echo "  bash scripts/card_notes.sh --init" >&2
  exit 2
fi

if [ "$CMD" = "write" ]; then
  if [ -z "$TITLE" ]; then
    printf '{"ok":false,"error":"title_required","hint":"pass --title \\"<一句话主旨>\\""}\n'
    exit 2
  fi
  py_args=(write --title "$TITLE")
  [ "$DRY_RUN" = "true" ] && py_args+=(--dry-run)
  CARD_VAULT_DIR="$VAULT_DIR" \
  CARD_NOTES_DIR_ABS="$CARD_NOTES_DIR_ABS" \
  CARD_NOTES_REL_DIR="$CARD_NOTES_REL_DIR" \
  CARD_SEARCH_FOLDER="$CARD_SEARCH_FOLDER" \
  CARD_STATE_DIR="$CARD_STATE_DIR_ABS" \
    python3 "$PY_SCRIPT" "${py_args[@]}"
  exit $?
fi

if [ "$CMD" = "link" ]; then
  if [ -z "$FROM_NOTE" ] || [ -z "$TO_NOTE" ]; then
    printf '{"ok":false,"error":"link_args_required","hint":"pass --from <path> --to <path>"}\n'
    exit 2
  fi
  py_args=(link --from "$FROM_NOTE" --to "$TO_NOTE")
  [ "$DRY_RUN" = "true" ] && py_args+=(--dry-run)
  CARD_VAULT_DIR="$VAULT_DIR" \
  CARD_NOTES_DIR_ABS="$CARD_NOTES_DIR_ABS" \
  CARD_NOTES_REL_DIR="$CARD_NOTES_REL_DIR" \
  CARD_SEARCH_FOLDER="$CARD_SEARCH_FOLDER" \
  CARD_STATE_DIR="$CARD_STATE_DIR_ABS" \
    python3 "$PY_SCRIPT" "${py_args[@]}"
  exit $?
fi
