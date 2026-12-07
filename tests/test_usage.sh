#!/usr/bin/env bash
# tests/test_usage.sh — codex-usage.sh reads Codex usage from rollout files.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

U="$S/codex-usage.sh"
NOW=1796000000
export CODEX_USE_NOW=$NOW

new_sessions() { CODEX_USE_SESSIONS=$(mk_tmp)/sessions; mkdir -p "$CODEX_USE_SESSIONS"; export CODEX_USE_SESSIONS; }
rf() { echo "$CODEX_USE_SESSIONS/2026/12/08/rollout-2026-12-08T10-00-00-$1.jsonl"; }

CASE=high_reading_counts_at_any_age
new_sessions
write_rollout "$(rf a)" $((NOW-7200)) 91 $((NOW+3600)) null 0
assert_eq "$(bash "$U")" "primary=91 secondary=unknown"
pass

CASE=low_reading_freshness
new_sessions
write_rollout "$(rf a)" $((NOW-1200)) 50 $((NOW+3600)) 50 $((NOW+86400))
assert_eq "$(bash "$U")" "primary=unknown secondary=unknown" "20 min old"
new_sessions
write_rollout "$(rf a)" $((NOW-300)) 50 $((NOW+3600)) 50 $((NOW+86400))
assert_eq "$(bash "$U")" "primary=50 secondary=50" "5 min old"
pass

CASE=reading_past_reset_is_unknown
new_sessions
write_rollout "$(rf a)" $((NOW-60)) 10 $((NOW+3600)) 95 $((NOW-1))
assert_eq "$(bash "$U")" "primary=10 secondary=unknown"
pass

CASE=only_premium_entries
new_sessions
write_premium "$(rf a)" $((NOW-60))
write_premium "$(rf a)" $((NOW-30))
assert_eq "$(bash "$U")" "primary=unknown secondary=unknown"
assert_eq "$(bash "$U" --json | jq -c .)" '{"primary":"unknown","secondary":"unknown","source":null}'
pass

CASE=codex_then_premium_keeps_codex
new_sessions
write_rollout "$(rf a)" $((NOW-60)) 33 $((NOW+3600)) 44 $((NOW+86400)) premium-first
write_premium "$(rf a)" $((NOW-30))
assert_eq "$(bash "$U")" "primary=33 secondary=44"
pass

CASE=zst_newest_with_and_without_zstd
if command -v zstd >/dev/null 2>&1; then
  new_sessions
  old=$(rf old); newf=$(rf new)
  write_rollout "$old" $((NOW-60)) 20 $((NOW+3600)) 21 $((NOW+86400))
  write_rollout "$newf" $((NOW-30)) 92 $((NOW+3600)) 22 $((NOW+86400))
  zstd -q --rm "$newf"
  set_mtime "$old" $(( $(date +%s) - 600 ))
  set_mtime "$newf.zst" $(( $(date +%s) - 60 ))
  assert_eq "$(bash "$U")" "primary=92 secondary=22" "with zstd"
  # a PATH that has jq and the base tools but no zstd
  bin=$(mk_tmp)/bin; mkdir -p "$bin"
  ln -s "$(command -v jq)" "$bin/jq"
  for d in /usr/bin /bin; do [ ! -x "$d/zstd" ] || fail "zstd in $d; cannot build a PATH without it"; done
  got=$(PATH="$bin:/usr/bin:/bin" bash "$U")
  assert_eq "$got" "primary=20 secondary=21" "without zstd"
  pass
else
  echo "SKIP $CASE (zstd not installed)"
fi

CASE=rollout_flag_json_and_exact_90
new_sessions
older=$(rf older); newer=$(rf newer)
write_rollout "$older" $((NOW-120)) 12 $((NOW+3600)) 90 $((NOW+86400))
write_rollout "$newer" $((NOW-60)) 70 $((NOW+3600)) 71 $((NOW+86400))
set_mtime "$older" $(( $(date +%s) - 600 ))
assert_eq "$(bash "$U")" "primary=70 secondary=71" "newest file wins"
assert_eq "$(bash "$U" --rollout "$older")" "primary=12 secondary=90" "--rollout"
j=$(bash "$U" --rollout "$older" --json)
assert_eq "$(jq -c '[.primary, .secondary]' <<<"$j")" "[12,90]"
assert_eq "$(jq -r .source <<<"$j")" "$older"
assert_eq "$(jq -r 'keys | join(",")' <<<"$j")" "primary,secondary,source"
pass

CASE=bad_args_exit_2
rc=0; bash "$U" --bogus >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2 "--bogus"
rc=0; bash "$U" --rollout >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2 "--rollout without file"
rc=0; bash "$U" --rollout /nonexistent/rollout-x.jsonl >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2 "--rollout missing file"
rc=0; bash "$U" --help >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 0 "--help"
pass

CASE=test_real_lines
new_sessions
f=$(rf real)
mkdir -p "$(dirname "$f")"
cat > "$f" <<'EOF'
{"timestamp":"2026-11-29T10:36:29.880Z","ordinal":11,"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"premium","limit_name":null,"primary":null,"secondary":null,"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"individual_limit":null,"spend_control_reached":null,"plan_type":null,"rate_limit_reached_type":null}}}
{"timestamp":"2026-11-23T22:49:16.483Z","ordinal":20,"type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":1.0,"window_minutes":300,"resets_at":1795492093},"secondary":{"used_percent":25.0,"window_minutes":10080,"resets_at":1795556927},"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"individual_limit":null,"spend_control_reached":null,"plan_type":"plus","rate_limit_reached_type":null}}}
EOF
assert_eq "$(CODEX_USE_NOW=1795474456 bash "$U")" "primary=1 secondary=25"
pass

CASE=partial_last_line_is_skipped
new_sessions
write_rollout "$(rf a)" $((NOW-60)) 40 $((NOW+3600)) 41 $((NOW+86400))
printf '{"timestamp":"2026-12-08T10:00:00.000Z","type":"event_msg","payload":{"rate_limits":{"limit_id":"codex","primary":{"used_per' >> "$(rf a)"
assert_eq "$(bash "$U")" "primary=40 secondary=41"
pass

CASE=null_codex_entry_does_not_hide_older_reading
new_sessions
write_rollout "$(rf a)" $((NOW-120)) 91 $((NOW+3600)) 30 $((NOW+86400))
write_rollout "$(rf a)" $((NOW-60)) null 0 null 0
assert_eq "$(bash "$U")" "primary=91 secondary=30" "same file"
new_sessions
older=$(rf older); newer=$(rf newer)
write_rollout "$older" $((NOW-120)) 92 $((NOW+3600)) 93 $((NOW+86400))
write_rollout "$newer" $((NOW-60)) null 0 null 0
set_mtime "$older" $(( $(date +%s) - 600 ))
j=$(bash "$U" --json)
assert_eq "$(jq -c '[.primary, .secondary]' <<<"$j")" "[92,93]" "older file"
assert_eq "$(jq -r .source <<<"$j")" "$older" "source"
pass
