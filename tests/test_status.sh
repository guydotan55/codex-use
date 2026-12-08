#!/usr/bin/env bash
# tests/test_status.sh — codex-status.sh --terminal: limit-hit and --usage-stop.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

NOW=1796000000
export CODEX_USE_NOW=$NOW
ST="$S/codex-status.sh"
PIDS=""
cleanup_all() {
  local p
  for p in $PIDS; do kill "$p" 2>/dev/null || true; done
  cleanup_tmp
}
trap cleanup_all EXIT

# make_attempt <name> <thread_id> <running|dead>: sets $a to the attempt dir.
# (Not run in $(...): a background sleep would hold the substitution open.)
make_attempt() {
  local run="$CODEX_USE_STATE/runs/r-$1" att pid="" ps_start=""
  att="$run/attempt-1"
  mkdir -p "$att"
  jq -n --arg r "$run" --arg t "$2" '{run_dir:$r, dir:"/nonexistent", is_git:false, branch:"",
    start_sha:"", mode:"build", thread_id:$t, git_common_dir:"", refs_before:{}, created:"2026-12-08T10:00:00Z"}' > "$run/run.json"
  if [ "$3" = running ]; then
    sleep 60 >/dev/null 2>&1 & pid=$!; PIDS="$PIDS $pid"
    ps_start=$(ps -o lstart= -p "$pid" | sed 's/^ *//; s/ *$//')
  fi
  jq -n --arg pid "$pid" --arg ps "$ps_start" '{model:"m1", effort:"low", mode:"build", attempt:1,
    started:"2026-12-08T10:00:00Z", started_epoch:1796000000,
    pid:($pid | tonumber? // null), pid_start:(if $ps == "" then null else $ps end), finished:null}' > "$att/meta.json"
  printf '%s\n' "{\"type\":\"thread.started\",\"thread_id\":\"$2\"}" '{"type":"turn.started"}' > "$att/events.jsonl"
  : > "$att/stderr.log"
  a=$(cd "$att" && pwd -P)
}
rollout_for() { echo "$CODEX_USE_SESSIONS/2026/12/08/rollout-2026-12-08T10-00-00-$1.jsonl"; }

CASE=limit_hit
make_attempt limit t-limit dead
cat >> "$a/events.jsonl" <<'EOF'
{"type":"error","message":"You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 3:41 PM."}
{"type":"turn.failed","error":{"message":"You’ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 3:41 PM."}}
EOF
echo 1 > "$a/exit_code"
assert_eq "$(bash "$ST" --terminal "$a")" "TERMINAL limit-hit exit_code=1 $a"
assert_eq "$(bash "$ST" --terminal "$a" --usage-stop 90)" "TERMINAL limit-hit exit_code=1 $a" "with --usage-stop"
pass

CASE=limit_text_in_command_output_is_not_limit_hit
make_attempt cmdout t-cmd dead
cat >> "$a/events.jsonl" <<'EOF'
{"type":"item.completed","item":{"id":"item_3","type":"command_execution","command":"/bin/zsh -lc 'bash tests/run.sh'","aggregated_output":"FAIL: You’ve hit your usage limit (fixture text)\n{\"type\":\"error\",\"message\":\"hit your usage limit\"}\n","exit_code":0,"status":"completed"}}
{"type":"turn.completed","usage":{"input_tokens":1,"cached_input_tokens":0,"output_tokens":1,"reasoning_output_tokens":0}}
EOF
echo 0 > "$a/exit_code"
out=$(bash "$ST" --terminal "$a")
assert_eq "$out" "TERMINAL finished-ok exit_code=0 $a"
assert_not_contains "$out" "limit-hit"
pass

CASE=limit_message_with_exit_0_is_not_limit_hit
make_attempt exit0 t-exit0 dead
cat >> "$a/events.jsonl" <<'EOF'
{"type":"error","message":"You’ve hit your usage limit."}
{"type":"turn.completed","usage":null}
EOF
echo 0 > "$a/exit_code"
assert_eq "$(bash "$ST" --terminal "$a")" "TERMINAL finished-ok exit_code=0 $a"
pass

CASE=running_high_usage_stops
make_attempt high t-high running
write_rollout "$(rollout_for t-high)" $((NOW-7200)) 91 $((NOW+3600)) 40 $((NOW+86400))
assert_eq "$(bash "$ST" --terminal "$a" --usage-stop 90)" "TERMINAL usage-high primary=91 secondary=unknown $a"
rc=0; out=$(bash "$ST" --terminal "$a") || rc=$?
assert_eq "$rc" 1 "without --usage-stop: exit"
assert_eq "$out" "" "without --usage-stop: output"
pass

CASE=running_weekly_high_usage_stops
make_attempt weekly t-weekly running
write_rollout "$(rollout_for t-weekly)" $((NOW-60)) 12 $((NOW+3600)) 93 $((NOW+86400))
assert_eq "$(bash "$ST" --terminal "$a" --usage-stop 90)" "TERMINAL usage-high primary=12 secondary=93 $a"
pass

CASE=running_fresh_low_or_unknown_keeps_waiting
make_attempt low t-low running
write_rollout "$(rollout_for t-low)" $((NOW-60)) 50 $((NOW+3600)) 50 $((NOW+86400))
rc=0; out=$(bash "$ST" --terminal "$a" --usage-stop 90) || rc=$?
assert_eq "$rc/$out" "1/" "fresh 50%"
make_attempt none t-none running
rc=0; out=$(bash "$ST" --terminal "$a" --usage-stop 90) || rc=$?
assert_eq "$rc/$out" "1/" "no rollout (unknown)"
make_attempt stale t-stale running
write_rollout "$(rollout_for t-stale)" $((NOW-3600)) 80 $((NOW+3600)) 80 $((NOW+86400))
rc=0; out=$(bash "$ST" --terminal "$a" --usage-stop 50) || rc=$?
assert_eq "$rc/$out" "1/" "stale 80% is unknown"
pass

CASE=other_runs_rollout_is_not_read
make_attempt mine t-mine running
write_rollout "$(rollout_for t-other)" $((NOW-60)) 99 $((NOW+3600)) 99 $((NOW+86400))
rc=0; out=$(bash "$ST" --terminal "$a" --usage-stop 90) || rc=$?
assert_eq "$rc/$out" "1/"
pass

CASE=terminal_wins_over_usage
make_attempt fin t-done dead
echo '{"type":"turn.completed","usage":null}' >> "$a/events.jsonl"
echo 0 > "$a/exit_code"
write_rollout "$(rollout_for t-done)" $((NOW-60)) 95 $((NOW+3600)) 95 $((NOW+86400))
assert_eq "$(bash "$ST" --terminal "$a" --usage-stop 90)" "TERMINAL finished-ok exit_code=0 $a"
pass

CASE=bad_arguments
make_attempt args t-args running
for bad in "--usage-stop x" "--usage-stop 0" "--usage-stop 101" "--usage-stop" "extra" "--usage-stop 90 extra"; do
  rc=0
  # shellcheck disable=SC2086  # split the bad argument list on purpose
  err=$(bash "$ST" --terminal "$a" $bad 2>&1 >/dev/null) || rc=$?
  [ "$rc" -ne 0 ] || fail "--terminal <a> $bad: exit 0"
  [ -n "$err" ] || fail "--terminal <a> $bad: no message"
done
pass

CASE=help_lists_usage_stop
assert_contains "$(bash "$ST" --help)" "--usage-stop"
pass
