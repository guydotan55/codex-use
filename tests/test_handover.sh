#!/usr/bin/env bash
# tests/test_handover.sh — codex-handover.sh saves Codex's WIP and lists open work.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

H="$S/codex-handover.sh"
PIDS=""
cleanup_all() {
  local p
  for p in $PIDS; do kill "$p" 2>/dev/null || true; done
  cleanup_tmp
}
trap cleanup_all EXIT

DEFAULT_PLAN='# Plan

### Task A1: first
text
### Task A2: second
### Task 6: six
### Task 6b: six b

```
### Task Z9: inside a fence, not a task
```
'

# new_env [plan text]: main repo + linked worktree on feat/x + a finished,
# audited attempt-1. Sets T MAIN WT RUN ATT.
new_env() {
  local plan="${1:-$DEFAULT_PLAN}" common
  T=$(mk_tmp)
  MAIN="$T/main"; WT="$T/wt"
  git_init_repo "$MAIN"
  mkdir -p "$MAIN/docs"
  printf '%s' "$plan" > "$MAIN/docs/plan.md"
  echo "spec" > "$MAIN/docs/spec.md"
  echo '*.log' > "$MAIN/.gitignore"
  echo "base" > "$MAIN/src.txt"
  git -C "$MAIN" add -A; git -C "$MAIN" commit -q -m init
  echo "local.txt" >> "$MAIN/.git/info/exclude"
  git -C "$MAIN" worktree add -q -b feat/x "$WT"
  WT=$(cd "$WT" && pwd -P)
  common=$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)
  RUN="$CODEX_USE_STATE/runs/r-$(basename "$T")"
  ATT="$RUN/attempt-1"
  mkdir -p "$ATT"
  jq -n --arg run_dir "$RUN" --arg dir "$WT" --arg start_sha "$(git -C "$WT" rev-parse HEAD)" --arg common "$common" \
     '{run_dir:$run_dir, dir:$dir, is_git:true, branch:"feat/x", start_sha:$start_sha, mode:"build",
       thread_id:"t1", git_common_dir:$common, refs_before:{}, created:"2026-12-08T09:00:00Z",
       last_audit:{at:"2026-12-08T10:00:05Z", refs:"all", breach:false}}' > "$RUN/run.json"
  jq -n '{attempt:1, finished:"2026-12-08T10:00:00Z", exit_code:143}' > "$ATT/meta.json"
  printf 'GOAL: build the plan\n' > "$ATT/brief.md"
  echo "x" > "$WT/x.log"
  echo "mine" > "$WT/local.txt"
}
wt_commit() { # wt_commit <file> [git commit args...]
  local f="$1"; shift
  echo "$RANDOM" >> "$WT/$f"; git -C "$WT" add "$f"; git -C "$WT" commit -q "$@"
}
make_dirty() { # a tracked change, staged, plus a new untracked file
  echo "half written" >> "$WT/src.txt"; git -C "$WT" add src.txt
  echo "brand new" > "$WT/new.txt"
}
run_h() { # sets RC OUT ERR; runs from $1 (cwd), rest = args
  local cwd="$1"; shift
  RC=0
  OUT=$(cd "$cwd" && bash "$H" "$@" 2>"$T/stderr") || RC=$?
  ERR=$(cat "$T/stderr")
}
tree_state() { echo "$(git -C "$WT" write-tree)|$(git -C "$WT" status --porcelain | tr '\n' ';')|$(git -C "$WT" symbolic-ref -q HEAD || echo detached)"; }

CASE=happy_path
new_env
wt_commit a1.txt -m "feat: a1" --trailer "Plan-Task: A1"
make_dirty
echo "untracked elsewhere" > "$MAIN/u.txt"
plan_sum=$(cksum < "$WT/docs/plan.md"); spec_sum=$(cksum < "$WT/docs/spec.md")
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md"
assert_eq "$RC" 0 "exit ($ERR)"
P="$RUN/codex-wip.patch"
[ -s "$P" ] || fail "no patch"
assert_contains "$(cat "$P")" "src.txt"
assert_contains "$(cat "$P")" "new.txt"
git -C "$WT" apply --check "$P" || fail "patch does not apply on the clean tree"
assert_eq "$(git -C "$WT" status --porcelain)" "" "status after"
[ -f "$WT/x.log" ] || fail "ignored file removed"
[ -f "$WT/local.txt" ] || fail "excluded file removed"
[ ! -e "$WT/new.txt" ] || fail "untracked file still there"
assert_eq "$(cksum < "$WT/docs/plan.md")" "$plan_sum" "plan"
assert_eq "$(cksum < "$WT/docs/spec.md")" "$spec_sum" "spec"
[ -f "$MAIN/u.txt" ] || fail "other checkout's untracked file removed"
for id in A2 6 6b; do assert_contains "$OUT" "UNTRAILERED $id"$'\n'; done
assert_not_contains "$OUT" "UNTRAILERED A1"
assert_not_contains "$OUT" "Z9"
assert_contains "$OUT" "HANDOVER OK patch=$P bytes=$(wc -c < "$P" | tr -d ' ')"
pass

CASE=task_6_does_not_cover_6b
new_env
wt_commit a.txt -m "feat: six" --trailer "Plan-Task: 6"
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md"
assert_eq "$RC" 0 "exit ($ERR)"
assert_contains "$OUT" "UNTRAILERED 6b"
assert_not_contains "$OUT" "UNTRAILERED 6"$'\n'
pass

CASE=trailers_only_from_the_final_block
new_env
wt_commit a.txt -m subj --trailer "Plan-Task: A2" --trailer "Co-Authored-By: x <x@example.com>"
wt_commit b.txt -m "feat: six" -m "Plan-Task: 6" -m "More text in a later paragraph."
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md"
assert_eq "$RC" 0 "exit ($ERR)"
assert_not_contains "$OUT" "UNTRAILERED A2"
assert_contains "$OUT" "UNTRAILERED 6"$'\n'
pass

TWO_SLICE='# Plan
### Task A1: slice 1
### Task A2: slice 1
### Task B1: slice 2
### Task B2: slice 2
'
CASE=tasks_limits_to_the_slice
new_env "$TWO_SLICE"
wt_commit b.txt -m "feat: b1" --trailer "Plan-Task: B1"
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md" --tasks B1,B2
assert_eq "$RC" 0 "exit ($ERR)"
assert_contains "$OUT" "UNTRAILERED B2"
assert_not_contains "$OUT" "UNTRAILERED A"
assert_not_contains "$OUT" "UNTRAILERED B1"
pass

CASE=tasks_trailer_outside_slice_is_an_error
new_env "$TWO_SLICE"
wt_commit a.txt -m "feat: a1" --trailer "Plan-Task: A1"
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md" --tasks B1,B2
assert_eq "$RC" 3 "exit"
assert_contains "$ERR" "HANDOVER PLAN ERROR"
assert_contains "$ERR" "A1"
new_env "$TWO_SLICE"
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md" --tasks C9
assert_eq "$RC" 3 "unknown --tasks id"
assert_contains "$ERR" "C9"
pass

CASE=unknown_trailer_keeps_everything
new_env
wt_commit a.txt -m "feat: a9" --trailer "Plan-Task: A9"
make_dirty
before=$(git -C "$WT" write-tree); porcelain=$(git -C "$WT" status --porcelain)
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md"
assert_eq "$RC" 3 "exit"
assert_contains "$ERR" "HANDOVER PLAN ERROR"
assert_contains "$ERR" "A9"
assert_eq "$(git -C "$WT" write-tree)" "$before" "index"
assert_eq "$(git -C "$WT" status --porcelain)" "$porcelain" "status"
[ -s "$RUN/codex-wip.patch" ] || fail "patch not kept"
pass

CASE=plan_without_tasks
new_env "# Plan
## Task Overview
nothing here
"
make_dirty
before=$(git -C "$WT" write-tree)
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md"
assert_eq "$RC" 3 "exit"
assert_eq "$(git -C "$WT" write-tree)" "$before" "index"
pass

CASE=wrong_branch_refused
new_env; make_dirty
jq '.branch = "main" | .dir = $d' --arg d "$(cd "$MAIN" && pwd -P)" "$RUN/run.json" > "$T/rj" && mv "$T/rj" "$RUN/run.json"
s=$(git -C "$MAIN" status --porcelain)
run_h "$T" "$ATT"
assert_eq "$RC" 1 "main"
assert_contains "$ERR" "HANDOVER REFUSED"
assert_eq "$(git -C "$MAIN" status --porcelain)" "$s" "main tree"
new_env; make_dirty
git -C "$WT" checkout -q --detach
s=$(tree_state)
run_h "$T" "$ATT"
assert_eq "$RC" 1 "detached"
assert_eq "$(tree_state)" "$s" "detached tree"
new_env; make_dirty
jq '.branch = "feat/y"' "$RUN/run.json" > "$T/rj" && mv "$T/rj" "$RUN/run.json"
s=$(tree_state)
run_h "$T" "$ATT"
assert_eq "$RC" 1 "other branch"
assert_eq "$(tree_state)" "$s" "other branch tree"
[ ! -e "$RUN/codex-wip.patch" ] || fail "patch written on a refusal"
pass

CASE=dir_must_be_the_worktree_root
new_env; make_dirty
jq '.dir = $d' --arg d "$WT/docs" "$RUN/run.json" > "$T/rj" && mv "$T/rj" "$RUN/run.json"
s=$(tree_state)
run_h "$MAIN" "$ATT"
assert_eq "$RC" 1 "subdirectory dir"
assert_contains "$ERR" "HANDOVER REFUSED"
assert_eq "$(tree_state)" "$s" "tree"
[ -f "$WT/new.txt" ] || fail "untracked file removed"
[ ! -e "$RUN/codex-wip.patch" ] || fail "patch written on a refusal"
pass

# fake_git <cwd>: a long-running process named "git" with that cwd.
fake_git() {
  local fake="$T/fakebin"
  if [ ! -x "$fake/git" ]; then
    mkdir -p "$fake"; cp /bin/sleep "$fake/git"
    # macOS kills a plain copy of a signed system binary; an ad-hoc signature fixes that
    if command -v codesign >/dev/null 2>&1; then codesign -f -s - "$fake/git" 2>/dev/null; fi
  fi
  (cd "$1" && exec "$fake/git" 30) >/dev/null 2>&1 &
  PIDS="$PIDS $!"
  sleep 0.5
}

CASE=stale_lock_removed
new_env; make_dirty
lock=$(git -C "$WT" rev-parse --path-format=absolute --git-path index.lock)
: > "$lock"
fake_git "$MAIN"   # a git process in a different checkout does not make the lock live
run_h "$MAIN" "$ATT"
assert_eq "$RC" 0 "exit ($ERR)"
[ ! -e "$lock" ] || fail "stale lock kept"
assert_eq "$(git -C "$WT" status --porcelain)" "" "status"
pass

CASE=live_git_process_keeps_lock
new_env; make_dirty
lock=$(git -C "$WT" rev-parse --path-format=absolute --git-path index.lock)
: > "$lock"
fake_git "$WT/docs"
s=$(git -C "$WT" status --porcelain)
run_h "$MAIN" "$ATT"
assert_eq "$RC" 1 "exit"
assert_contains "$ERR" "HANDOVER REFUSED"
[ -e "$lock" ] || fail "live lock removed"
assert_eq "$(git -C "$WT" status --porcelain)" "$s" "tree"
pass

CASE=needs_finish_and_audit
new_env
jq '.finished = null' "$ATT/meta.json" > "$T/m" && mv "$T/m" "$ATT/meta.json"
run_h "$MAIN" "$ATT"; assert_eq "$RC" 1 "finished null"; assert_contains "$ERR" "HANDOVER REFUSED"
new_env
jq 'del(.last_audit)' "$RUN/run.json" > "$T/rj" && mv "$T/rj" "$RUN/run.json"
run_h "$MAIN" "$ATT"; assert_eq "$RC" 1 "no last_audit"
new_env
jq '.last_audit.at = "2026-12-08T09:59:59Z"' "$RUN/run.json" > "$T/rj" && mv "$T/rj" "$RUN/run.json"
run_h "$MAIN" "$ATT"; assert_eq "$RC" 1 "audit before finish"
pass

CASE=fix_round_findings
new_env
A2="$RUN/attempt-2"; mkdir -p "$A2"
jq -n '{attempt:2, finished:"2026-12-08T11:00:00Z", exit_code:143}' > "$A2/meta.json"
jq '.last_audit.at = "2026-12-08T11:00:01Z"' "$RUN/run.json" > "$T/rj" && mv "$T/rj" "$RUN/run.json"
cat > "$A2/brief.md" <<'EOF'
GOAL: fix the review findings below, one commit per finding
FINDINGS:
1. src.txt:1 — wrong — right
2. src.txt:2 — wrong
   (continued on a second line)
3. src.txt:3 — wrong — right
DON'T: anything not listed above
DONE WHEN: every finding fixed and committed; tests still pass
EOF
wt_commit a.txt -m "fix one" --trailer "Plan-Task: fix-1"
wt_commit a.txt -m "fix three" --trailer "Plan-Task: fix-3"
run_h "$MAIN" "$A2" --plan "$WT/docs/plan.md"
assert_eq "$RC" 0 "exit ($ERR)"
assert_contains "$OUT" "OPEN_FINDING 2"
assert_not_contains "$OUT" "OPEN_FINDING 1"
assert_not_contains "$OUT" "OPEN_FINDING 3"
wt_commit a.txt -m "fix seven" --trailer "Plan-Task: fix-7"
run_h "$MAIN" "$A2" --plan "$WT/docs/plan.md"
assert_eq "$RC" 3 "unknown fix-7"
assert_contains "$ERR" "fix-7"
pass

CASE=findings_with_caps_continuation_lines
new_env
cat > "$ATT/brief.md" <<'EOF'
GOAL: fix the review findings below, one commit per finding
FINDINGS:
1. src.txt:1 — wrong — right
2. src.txt:2 — wrong
NOTE: this belongs to finding 2
   WARNING: so does this
3. src.txt:3 — wrong — right
4. src.txt:4 — wrong — right
DON'T: anything not listed above
1. not a finding (after DON'T)
DONE WHEN: every finding fixed and committed; tests still pass
ENVIRONMENT
- You run with no sandbox
FINAL REPORT (this exact structure)
## Done
EOF
wt_commit a.txt -m "fix one" --trailer "Plan-Task: fix-1"
wt_commit a.txt -m "fix three" --trailer "Plan-Task: fix-3"
run_h "$MAIN" "$ATT" --plan "$WT/docs/plan.md"
assert_eq "$RC" 0 "exit ($ERR)"
assert_contains "$OUT" "OPEN_FINDING 2"
assert_contains "$OUT" "OPEN_FINDING 4"
assert_not_contains "$OUT" "OPEN_FINDING 1"
assert_not_contains "$OUT" "OPEN_FINDING 3"
pass

CASE=usage_errors
new_env
run_h "$MAIN"; [ "$RC" -ne 0 ] || fail "no args exit 0"
run_h "$MAIN" "$ATT" --tasks A1; [ "$RC" -ne 0 ] || fail "--tasks without --plan exit 0"
run_h "$MAIN" "$ATT" --bogus; [ "$RC" -ne 0 ] || fail "--bogus exit 0"
run_h "$MAIN" --help; assert_eq "$RC" 0 "--help"; assert_contains "$OUT" "--tasks"
[ -x "$H" ] || fail "codex-handover.sh not executable"
pass
