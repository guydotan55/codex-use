#!/usr/bin/env bash
# codex-usage.sh — read Codex's own 5-hour and weekly usage percent from its
# rollout files (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl). Read-only.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: codex-usage.sh [--rollout <file>] [--json]

Prints the last known Codex usage per window:
  primary   = the 5-hour window   secondary = the weekly window
Text output:  primary=<pct|unknown> secondary=<pct|unknown>
--json:       {"primary":<int|"unknown">,"secondary":<int|"unknown">,"source":<path|null>}

Source: without --rollout, the 20 newest rollout-*.jsonl files under the
sessions dir (plus rollout-*.jsonl.zst when zstd is on PATH); the newest file
holding a codex entry wins. --rollout reads one file only (a run's own rollout).
Only entries with rate_limits.limit_id == "codex" and a non-null primary or
secondary window count; premium/null entries are ignored.

A window is "unknown" when it is null, when its resets_at has passed, or when
the reading is below 90 and older than 15 minutes (usage only rises until the
reset, so a reading of 90 or more counts at any age).

Exit 0; bad arguments exit 2.
EOF
}

ROLLOUT="" JSON=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --json) JSON=1; shift ;;
    --rollout)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "codex-usage: --rollout needs <file>" >&2; exit 2; }
      ROLLOUT="$2"; shift 2 ;;
    *) echo "codex-usage: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

SESSIONS="${CODEX_USE_SESSIONS:-${CODEX_HOME:-$HOME/.codex}/sessions}"   # override only for tests
NOW="${CODEX_USE_NOW:-$(date +%s)}"                                         # override only for tests
case "$NOW" in ''|*[!0-9]*) echo "codex-usage: CODEX_USE_NOW must be epoch seconds" >&2; exit 2 ;; esac
command -v jq >/dev/null 2>&1 || { echo "codex-usage: jq not found" >&2; exit 2; }
[ -z "$ROLLOUT" ] || [ -f "$ROLLOUT" ] || { echo "codex-usage: rollout not found: $ROLLOUT" >&2; exit 2; }

HAVE_ZSTD=0
command -v zstd >/dev/null 2>&1 && HAVE_ZSTD=1

# last_entry <file>: the last line whose rate_limits.limit_id is "codex" with a
# non-null primary or secondary window, or nothing.
last_entry() {
  case "$1" in
    *.zst) [ "$HAVE_ZSTD" -eq 1 ] || return 0
           { zstd -dcq "$1" 2>/dev/null || true; } | { grep -F '"rate_limits"' || true; } ;;
    *)     { grep -F '"rate_limits"' "$1" 2>/dev/null || true; } ;;
  esac | jq -cR 'fromjson? | select(.payload.rate_limits.limit_id? == "codex")
      | select(.payload.rate_limits.primary != null or .payload.rate_limits.secondary != null)' 2>/dev/null | tail -1 || true
}

# newest_rollouts: up to 20 candidate files, newest mtime first.
newest_rollouts() {
  [ -d "$SESSIONS" ] || return 0
  local names=(-name 'rollout-*.jsonl')
  [ "$HAVE_ZSTD" -eq 1 ] && names=(\( -name 'rollout-*.jsonl' -o -name 'rollout-*.jsonl.zst' \))
  if stat -c %Y / >/dev/null 2>&1; then
    find "$SESSIONS" -type f "${names[@]}" -exec stat -c '%Y %n' {} + 2>/dev/null
  else
    find "$SESSIONS" -type f "${names[@]}" -exec stat -f '%m %N' {} + 2>/dev/null
  fi | sort -rn | head -20 | cut -d' ' -f2- || true
}

ENTRY="" SOURCE=""
if [ -n "$ROLLOUT" ]; then
  ENTRY=$(last_entry "$ROLLOUT")
  [ -z "$ENTRY" ] || SOURCE="$ROLLOUT"
else
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    ENTRY=$(last_entry "$f")
    if [ -n "$ENTRY" ]; then SOURCE="$f"; break; fi
  done <<EOF
$(newest_rollouts)
EOF
fi

[ -n "$ENTRY" ] || ENTRY='null'
RESULT=$(jq -c --argjson now "$NOW" --arg src "$SOURCE" '
  # jq 1.7 fromdateiso8601 rejects fractional seconds, so drop them first
  (try (.timestamp | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null) as $ts
  | def win($w):
      if ($w | type) != "object" or ($w.used_percent | type) != "number" then "unknown"
      else ($w.used_percent | floor) as $p
        | if ($w.resets_at | type) != "number" or $w.resets_at <= $now then "unknown"
          elif $p < 90 and ($ts == null or ($now - $ts) > 900) then "unknown"
          else $p end
      end;
    {primary: win(.payload.rate_limits.primary? // null),
     secondary: win(.payload.rate_limits.secondary? // null),
     source: (if $src == "" then null else $src end)}' <<<"$ENTRY" 2>/dev/null) \
  || RESULT='{"primary":"unknown","secondary":"unknown","source":null}'

if [ "$JSON" -eq 1 ]; then
  echo "$RESULT"
else
  jq -r '"primary=\(.primary) secondary=\(.secondary)"' <<<"$RESULT"
fi
