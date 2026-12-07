# tests/lib.sh — shared helpers for the codex-use test files (sourced, not run).
# shellcheck shell=bash

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
S="$ROOT/scripts"
export ROOT S

TMP_DIRS=()
cleanup_tmp() {
  local d
  for d in ${TMP_DIRS[@]+"${TMP_DIRS[@]}"}; do rm -rf "$d"; done
}
trap cleanup_tmp EXIT

# mk_tmp: a fresh temp dir under /tmp, removed when the test file exits.
mk_tmp() {
  local d
  d=$(mktemp -d /tmp/codex-use-test.XXXXXX)
  d=$(cd "$d" && pwd -P)
  TMP_DIRS+=("$d")
  echo "$d"
}

fail() { echo "FAIL ${CASE:-?}: $*" >&2; exit 1; }
pass() { echo "PASS ${CASE:-?}"; }

assert_eq() { # $1=got $2=want [$3=label]
  [ "$1" = "$2" ] || fail "${3:-value}: got [$1], want [$2]"
}
assert_contains() { # $1=haystack $2=needle
  case "$1" in *"$2"*) ;; *) fail "expected [$2] in: $1" ;; esac
}
assert_not_contains() {
  case "$1" in *"$2"*) fail "did not expect [$2] in: $1" ;; *) ;; esac
}

# iso_ms <epoch>: 2026-11-23T22:49:16.483Z style timestamp (milliseconds).
iso_ms() { jq -rn --argjson t "$1" '$t | todate | sub("Z$"; ".483Z")'; }

# window_json <pct|null> <reset>: one rate-limit window object, or null.
window_json() { # $1=pct $2=reset $3=minutes
  if [ "$1" = "null" ]; then echo null; return; fi
  jq -cn --argjson p "$1" --argjson r "$2" --argjson m "$3" \
    '{used_percent: ($p | . * 1.0), window_minutes: $m, resets_at: $r}'
}

# write_premium <file> <ts-epoch>: append one premium null entry (the real shape).
write_premium() {
  mkdir -p "$(dirname "$1")"
  jq -cn --arg ts "$(iso_ms "$2")" '{timestamp:$ts, ordinal:11, type:"event_msg",
    payload:{type:"token_count", info:null,
      rate_limits:{limit_id:"premium", limit_name:null, primary:null, secondary:null,
        credits:{has_credits:false, unlimited:false, balance:"0"},
        individual_limit:null, spend_control_reached:null, plan_type:null,
        rate_limit_reached_type:null}}}' >> "$1"
}

# write_rollout <file> <ts-epoch> <primary-pct|null> <primary-reset> \
#               <secondary-pct|null> <secondary-reset> [premium-first]
# Appends one codex rate_limits entry in the real rollout line shape
# (and, with premium-first, a premium null entry before it).
write_rollout() {
  local f="$1" ts="$2" pp="$3" pr="$4" sp="$5" sr="$6" pf="${7:-}"
  mkdir -p "$(dirname "$f")"
  [ "$pf" != "premium-first" ] || write_premium "$f" "$ts"
  jq -cn --arg ts "$(iso_ms "$ts")" \
     --argjson p "$(window_json "$pp" "$pr" 300)" --argjson s "$(window_json "$sp" "$sr" 10080)" \
    '{timestamp:$ts, ordinal:20, type:"event_msg",
      payload:{type:"token_count", info:null,
        rate_limits:{limit_id:"codex", limit_name:null, primary:$p, secondary:$s,
          credits:{has_credits:false, unlimited:false, balance:"0"},
          individual_limit:null, spend_control_reached:null, plan_type:"plus",
          rate_limit_reached_type:null}}}' >> "$f"
}

# set_mtime <file> <epoch>: portable mtime setter (touch -t wants local time).
set_mtime() {
  touch -t "$(date -r "$2" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$2" +%Y%m%d%H%M.%S)" "$1"
}

# git helpers: an isolated identity, no global config (HOME is a temp dir).
git_init_repo() { # $1=dir
  mkdir -p "$1"
  git -C "$1" init -q -b main
  git -C "$1" config user.name "Test"
  git -C "$1" config user.email "test@example.com"
  git -C "$1" config commit.gpgsign false
}
