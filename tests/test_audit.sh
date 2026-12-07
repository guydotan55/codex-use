#!/usr/bin/env bash
# tests/test_audit.sh — codex-status.sh --audit [--refs <list>] and last_audit.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

ST="$S/codex-status.sh"

# new_run: a main repo with a linked worktree on feat/x and a run.json built
# like codex-launch.sh does. Sets MAIN WT RUN.
new_run() {
  local t common refs
  t=$(mk_tmp)
  MAIN="$t/main"; WT="$t/wt"
  git_init_repo "$MAIN"
  echo one > "$MAIN/a.txt"; git -C "$MAIN" add a.txt; git -C "$MAIN" commit -q -m init
  git -C "$MAIN" update-ref refs/remotes/origin/x HEAD
  git -C "$MAIN" worktree add -q -b feat/x "$WT"
  WT=$(cd "$WT" && pwd -P)
  common=$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)
  refs=$(git --git-dir="$common" for-each-ref --format='%(refname) %(objectname)' \
    | jq -Rn '[inputs | split(" ") | {key: .[0], value: .[1]}] | from_entries')
  RUN="$CODEX_USE_STATE/runs/r-$(basename "$t")"
  mkdir -p "$RUN"
  jq -n --arg run_dir "$RUN" --arg dir "$WT" --arg branch feat/x --arg start_sha "$(git -C "$WT" rev-parse HEAD)" \
     --arg common "$common" --argjson refs "$refs" \
     '{run_dir:$run_dir, dir:$dir, is_git:true, branch:$branch, start_sha:$start_sha, mode:"build",
       thread_id:null, git_common_dir:$common, refs_before:$refs, created:"2026-12-08T10:00:00Z"}' > "$RUN/run.json"
}
audit() { # prints "<rc>" then the output
  local rc=0 out
  out=$(bash "$ST" --audit "$RUN" "$@" 2>&1) || rc=$?
  printf '%s\n%s\n' "$rc" "$out"
}

CASE=new_tag_is_a_breach_in_both_modes
new_run
git -C "$MAIN" tag v1
out=$(audit); assert_eq "$(head -1 <<<"$out")" 2 "default rc"; assert_contains "$out" "**BREACH** refs/tags/v1"
assert_eq "$(jq -c '.last_audit | [.refs, .breach]' "$RUN/run.json")" '["all",true]'
out=$(audit --refs heads,tags); assert_eq "$(head -1 <<<"$out")" 2 "heads,tags rc"; assert_contains "$out" "**BREACH** refs/tags/v1"
assert_eq "$(jq -c '.last_audit | [.refs, .breach]' "$RUN/run.json")" '["heads,tags",true]'
pass

CASE=remotes_and_stash_only_count_by_default
new_run
echo two > "$MAIN/a.txt"; git -C "$MAIN" commit -q -am two
git -C "$MAIN" update-ref refs/remotes/origin/x HEAD
git -C "$MAIN" update-ref refs/stash HEAD
out=$(audit); assert_eq "$(head -1 <<<"$out")" 2 "default rc"
assert_contains "$out" "**BREACH** refs/remotes/origin/x"
assert_contains "$out" "**BREACH** refs/stash"
assert_contains "$out" "**BREACH** refs/heads/main"
git -C "$MAIN" update-ref refs/heads/main "$(jq -r '.refs_before["refs/heads/main"]' "$RUN/run.json")"
out=$(audit --refs heads,tags); assert_eq "$(head -1 <<<"$out")" 0 "heads,tags rc"
assert_contains "$out" "AUDIT OK"
assert_eq "$(jq -c '.last_audit | [.refs, .breach]' "$RUN/run.json")" '["heads,tags",false]'
out=$(audit --refs remotes); assert_eq "$(head -1 <<<"$out")" 2 "remotes rc"
assert_contains "$out" "refs/remotes/origin/x"; assert_not_contains "$out" "refs/stash"
pass

CASE=own_branch_moving_is_ok
new_run
echo three > "$WT/b.txt"; git -C "$WT" add b.txt; git -C "$WT" commit -q -m b
out=$(audit); assert_eq "$(head -1 <<<"$out")" 0 "rc"
assert_contains "$out" "AUDIT OK"
assert_contains "$out" "run branch refs/heads/feat/x"
assert_eq "$(jq -r '.last_audit.breach' "$RUN/run.json")" false
at=$(jq -r '.last_audit.at' "$RUN/run.json")
case "$at" in 20[0-9][0-9]-[01][0-9]-[0-3][0-9]T[0-2][0-9]:[0-5][0-9]:[0-5][0-9]Z) ;; *) fail "last_audit.at not ISO: $at" ;; esac
pass

CASE=bad_refs_values
new_run
for bad in bogus "" "heads,bogus" "heads,"; do
  rc=0; bash "$ST" --audit "$RUN" --refs "$bad" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "--refs '$bad' exit 0"
done
rc=0; bash "$ST" --audit "$RUN" --refs >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "--refs without value exit 0"
rc=0; bash "$ST" --audit "$RUN" extra >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "extra arg exit 0"
pass

CASE=help_lists_refs
assert_contains "$(bash "$ST" --help)" "--refs"
pass
