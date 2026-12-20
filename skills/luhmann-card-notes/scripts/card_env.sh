#!/bin/bash
# card_env.sh — shared .env resolution for luhmann-card-notes.
#
# Sourced, never executed. Provides:
#   env_get KEY FILE         read one KEY=VALUE from a dotenv file
#   card_resolve_all         walk the priority chain and compute derived paths
#   card_load_config         resolve + verify VAULT_DIR, create state dir
#   card_config_info         print resolved values, sources, and search path
#
# Resolution order, highest priority first:
#   1. process environment          VAULT_DIR=/x bash card_notes.sh write ...
#   2. <cwd>/.mario-skills/.env     project-level, shared by all mario skills
#   3. ~/.mario-skills/.env        user-level, shared by all mario skills
#   4. built-in defaults
#
# Values are PARSED, never `source`d. A .env may contain `$(...)` or `;`;
# sourcing it would hand arbitrary code execution to a credentials file.

CARD_ENV_HOME_FILE="${MARIO_SKILLS_ENV:-$HOME/.mario-skills/.env}"
CARD_ENV_PROJECT_FILE="${MARIO_SKILLS_PROJECT_ENV:-$PWD/.mario-skills/.env}"

CARD_DEFAULT_VAULT_DIR="$HOME/Documents/Obsidian"
CARD_DEFAULT_NOTES_DIR="raw/notes"
CARD_DEFAULT_STATE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/luhmann-card-notes"

# Snapshot inherited process env before anything reassigns these names.
CARD_SNAP_VAULT_DIR="${VAULT_DIR-}"
CARD_SNAP_NOTES_DIR="${NOTES_DIR-}"
CARD_SNAP_STATE_DIR="${NOTES_STATE_DIR-}"

# Prints KEY's value from a dotenv file; last definition wins. Returns 1 when
# the key is absent, so callers can chain layers with `elif val=$(...)`.
env_get() {
  local want="$1" file="$2" line key val found=""
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in export[[:space:]]*) line="${line#export }" ;; esac
    case "$line" in *=*) ;; *) continue ;; esac

    key="${line%%=*}"
    val="${line#*=}"
    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    case "$val" in
      \"*\") val="${val:1:${#val}-2}" ;;
      \'*\') val="${val:1:${#val}-2}" ;;
    esac

    [ "$key" = "$want" ] && found="$val"
  done < "$file"

  [ -n "$found" ] || return 1
  printf '%s' "$found"
}

# Walks the priority chain for KEY and records which layer answered.
# Records go into CARD_RESOLVED_RECORDS (key<TAB>value<TAB>source) rather than
# RESOLVED_<KEY> variables, because reading those back would require indirect
# expansion.
card_resolve_setting() {
  local key="$1" current="$2" default="$3"
  local val="" src=""

  if [ -n "$current" ]; then
    val="$current"
    src="process.env"
  elif val="$(env_get "$key" "$CARD_ENV_PROJECT_FILE")"; then
    src="<cwd>/.mario-skills/.env"
  elif val="$(env_get "$key" "$CARD_ENV_HOME_FILE")"; then
    src="~/.mario-skills/.env"
  else
    val="$default"
    src="built-in default"
  fi

  CARD_RESOLVED_RECORDS="${CARD_RESOLVED_RECORDS}${key}"$'\t'"${val}"$'\t'"${src}"$'\n'
}

card_expand_tilde() {
  local v="$1"
  case "$v" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s' "$HOME/${v#\~/}" ;;
    *) printf '%s' "$v" ;;
  esac
}

# Strips trailing slashes (except for "/" itself).
card_strip_slash() {
  local v="$1"
  while [ "${#v}" -gt 1 ] && [ "${v%/}" != "$v" ]; do
    v="${v%/}"
  done
  printf '%s' "$v"
}

# Resolves every key this skill owns, per key independently. Also computes:
#   CARD_NOTES_DIR_ABS   absolute notes directory
#   CARD_NOTES_REL_DIR   vault-relative notes dir ("" when outside vault)
#   CARD_SEARCH_FOLDER   value to pass as MCP `folder=` ("" when not usable)
#   CARD_STATE_DIR_ABS   absolute state dir
# Records are emitted in this order: VAULT_DIR NOTES_DIR NOTES_STATE_DIR.
card_resolve_all() {
  CARD_RESOLVED_RECORDS=""

  card_resolve_setting VAULT_DIR       "$CARD_SNAP_VAULT_DIR" "$CARD_DEFAULT_VAULT_DIR"
  card_resolve_setting NOTES_DIR       "$CARD_SNAP_NOTES_DIR" "$CARD_DEFAULT_NOTES_DIR"
  card_resolve_setting NOTES_STATE_DIR "$CARD_SNAP_STATE_DIR" "$CARD_DEFAULT_STATE_DIR"

  local rec_key rec rec_src
  while IFS=$'\t' read -r rec_key rec rec_src; do
    [ -n "$rec_key" ] || continue
    case "$rec_key" in
      VAULT_DIR)
        VAULT_DIR="$(card_expand_tilde "$rec")"
        VAULT_DIR="$(card_strip_slash "$VAULT_DIR")"
        VAULT_DIR_SOURCE="$rec_src"
        ;;
      NOTES_DIR)
        CARD_NOTES_DIR_VALUE="$rec"
        NOTES_DIR_SOURCE="$rec_src"
        ;;
      NOTES_STATE_DIR)
        NOTES_STATE_DIR="$(card_expand_tilde "$rec")"
        NOTES_STATE_DIR_SOURCE="$rec_src"
        ;;
    esac
  done <<EOF
$CARD_RESOLVED_RECORDS
EOF

  # NOTES_DIR: relative values live under VAULT_DIR; absolute and ~ values are
  # used as-is. This is what lets the wizard accept either "raw/notes" or
  # "/some/other/dir".
  case "$CARD_NOTES_DIR_VALUE" in
    /*) CARD_NOTES_DIR_ABS="$CARD_NOTES_DIR_VALUE" ;;
    "~") CARD_NOTES_DIR_ABS="$HOME" ;;
    "~/"*) CARD_NOTES_DIR_ABS="$HOME/${CARD_NOTES_DIR_VALUE#\~/}" ;;
    *) CARD_NOTES_DIR_ABS="$VAULT_DIR/$CARD_NOTES_DIR_VALUE" ;;
  esac
  CARD_NOTES_DIR_ABS="$(card_strip_slash "$CARD_NOTES_DIR_ABS")"

  CARD_STATE_DIR_ABS="$(card_strip_slash "$NOTES_STATE_DIR")"

  # Vault-relative folder for MCP `folder=`. Empty means the notes directory
  # is outside the vault (or is the vault root itself) and cannot be scoped by
  # a vault-relative folder argument.
  if [ "$CARD_NOTES_DIR_ABS" = "$VAULT_DIR" ]; then
    CARD_NOTES_REL_DIR=""
  else
    case "$CARD_NOTES_DIR_ABS" in
      "$VAULT_DIR"/*) CARD_NOTES_REL_DIR="${CARD_NOTES_DIR_ABS#"$VAULT_DIR"/}" ;;
      *) CARD_NOTES_REL_DIR="" ;;
    esac
  fi
  CARD_SEARCH_FOLDER="$CARD_NOTES_REL_DIR"
}

card_json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

# Returns 1 when no layer supplied VAULT_DIR (first run), 2 when VAULT_DIR is
# configured but missing on disk, 0 otherwise.
card_load_config() {
  card_resolve_all

  if [ "$VAULT_DIR_SOURCE" = "built-in default" ]; then
    CARD_CONFIG_ERROR="config_not_found"
    return 1
  fi

  if [ ! -d "$VAULT_DIR" ]; then
    CARD_CONFIG_ERROR="vault_dir_not_found"
    return 2
  fi

  mkdir -p "$CARD_STATE_DIR_ABS" 2>/dev/null || true
  CARD_CONFIG_ERROR=""
  return 0
}

card_config_not_found_json() {
  printf '{"ok":false,"error":"config_not_found","searched":["process.env","%s","%s"],"hint":"run: bash scripts/card_notes.sh --init"}\n' \
    "$(card_json_escape "$CARD_ENV_PROJECT_FILE")" \
    "$(card_json_escape "$CARD_ENV_HOME_FILE")"
}

card_config_error_json() {
  case "$CARD_CONFIG_ERROR" in
    config_not_found)
      card_config_not_found_json
      ;;
    vault_dir_not_found)
      printf '{"ok":false,"error":"vault_dir_not_found","path":"%s","hint":"check VAULT_DIR with --config-info"}\n' \
        "$(card_json_escape "$VAULT_DIR")"
      ;;
    *)
      printf '{"ok":false,"error":"config_error","hint":"run --config-info"}\n'
      ;;
  esac
}

card_searched_json() {
  local sp="$1"
  if [ "$sp" = "process.env" ]; then
    printf '{"path":"%s","source":"env","status":"present"}' "$sp"
  elif [ -f "$sp" ]; then
    printf '{"path":"%s","source":"file","status":"found"}' "$(card_json_escape "$sp")"
  else
    printf '{"path":"%s","source":"file","status":"absent"}' "$(card_json_escape "$sp")"
  fi
}

card_config_info() {
  local as_json="${1:-false}" rec_key rec_val rec_src mark sp sep=""

  card_load_config
  local rc=$?
  if [ $rc -ne 0 ]; then
    [ "$as_json" = "true" ] && card_config_error_json
    return $rc
  fi

  if [ "$as_json" = "true" ]; then
    printf '{"ok":true,"settings":{'
    while IFS=$'\t' read -r rec_key rec_val rec_src; do
      [ -n "$rec_key" ] || continue
      printf '%s"%s":{"value":"%s","source":"%s"}' "$sep" "$rec_key" \
        "$(card_json_escape "$rec_val")" "$(card_json_escape "$rec_src")"
      sep=","
    done <<EOF
$CARD_RESOLVED_RECORDS
EOF
    printf '},"derived":{"notes_abs_dir":"%s","notes_rel_dir":"%s","search_folder":"%s","state_dir":"%s"},"searched":[' \
      "$(card_json_escape "$CARD_NOTES_DIR_ABS")" \
      "$(card_json_escape "$CARD_NOTES_REL_DIR")" \
      "$(card_json_escape "$CARD_SEARCH_FOLDER")" \
      "$(card_json_escape "$CARD_STATE_DIR_ABS")"
    sep=""
    while IFS= read -r sp; do
      printf '%s%s' "$sep" "$(card_searched_json "$sp")"
      sep=","
    done <<EOF
process.env
$CARD_ENV_PROJECT_FILE
$CARD_ENV_HOME_FILE
EOF
    printf ']}\n'
    return 0
  fi

  echo "luhmann-card-notes — 已解析配置"
  echo ""
  while IFS=$'\t' read -r rec_key rec_val rec_src; do
    [ -n "$rec_key" ] || continue
    printf '  %-20s %s\n' "$rec_key" "${rec_val:-(empty)}"
  done <<EOF
$CARD_RESOLVED_RECORDS
EOF
  echo ""
  echo "派生值："
  printf '  %-20s %s\n' "notes_abs_dir" "$CARD_NOTES_DIR_ABS"
  printf '  %-20s %s\n' "notes_rel_dir" "${CARD_NOTES_REL_DIR:-(不在 vault 内)}"
  printf '  %-20s %s\n' "search_folder" "${CARD_SEARCH_FOLDER:-(空，无法按目录限定检索)}"
  printf '  %-20s %s\n' "state_dir" "$CARD_STATE_DIR_ABS"
  echo ""
  echo "来源（优先级从高到低）："
  while IFS=$'\t' read -r rec_key rec_val rec_src; do
    [ -n "$rec_key" ] || continue
    printf '  %-20s %s\n' "$rec_key" "$rec_src"
  done <<EOF
$CARD_RESOLVED_RECORDS
EOF
  echo ""
  echo "搜索路径："
  while IFS= read -r sp; do
    if [ "$sp" = "process.env" ]; then
      mark="checked"
    elif [ -f "$sp" ]; then
      mark="(found)"
    else
      mark="(absent)"
    fi
    printf '  [%s] %s\n' "$mark" "$sp"
  done <<EOF
process.env
$CARD_ENV_PROJECT_FILE
$CARD_ENV_HOME_FILE
EOF
  return 0
}
