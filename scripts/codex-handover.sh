#!/usr/bin/env bash
# codex-handover.sh — hand a stopped Codex build over to another builder: save
# Codex's uncommitted work as a patch, clean the worktree, and list the plan
# tasks and review findings that have no commit yet.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: codex-handover.sh <attempt_dir> [--plan <file> [--tasks <ID,ID,...>]]

Run it after codex-stop.sh, codex-status.sh --finish <attempt> and
codex-status.sh --audit <run>. Every git command runs as `git -C <dir>`, with
<dir> and the branch read from the run's run.json; the caller's cwd is never used.

Steps, in order:
  1. refuse unless meta.json .finished is set and run.json .last_audit.at is
     at or after it (so --finish and --audit both ran and Codex is not writing)
  2. refuse unless <dir> is the worktree root and on the run's branch
     (not main/master, not detached)
  3. a leftover index.lock is removed only when no git process has its cwd
     inside <dir>; otherwise refuse
  4. git add -A, then git diff --cached --binary HEAD > <run>/codex-wip.patch
  5. with --plan: check the Plan-Task trailers of <start_sha>..HEAD against the
     plan's "### Task <ID>" headings (ID = letters/digits, dot-separated, with a
     digit; whole-ID compare; headings inside ``` fences do not count) and
     fix-<n> trailers against the numbered FINDINGS list in <attempt>/brief.md
  6. git reset --hard and git clean -fd (never -x: ignored and excluded files stay)
  7. print UNTRAILERED <ID> per plan task with no Plan-Task trailer,
     OPEN_FINDING <n> per finding with no Plan-Task: fix-<n> commit, then
     HANDOVER OK patch=<path> bytes=<n>

--tasks  the current slice's plan IDs: each must be a plan task; a non-fix
         trailer outside the list is an error; UNTRAILERED lists only these.

Exit: 0 done; 1 refused, nothing changed ("HANDOVER REFUSED: <reason>" on stderr);
2 bad arguments; 3 plan/trailer error: patch kept, index restored exactly,
working tree untouched ("HANDOVER PLAN ERROR: <reason>"); 4 the final
reset/clean failed after the patch was written ("HANDOVER FAILED: <reason>").
EOF
}

bad_args() { echo "codex-handover: $*" >&2; usage >&2; exit 2; }
refuse() { echo "HANDOVER REFUSED: $*" >&2; exit 1; }

ATT_ARG="" PLAN="" TASKS="" HAVE_TASKS=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --plan) [ $# -ge 2 ] && [ -n "$2" ] || bad_args "--plan needs <file>"; PLAN="$2"; shift 2 ;;
    --tasks) [ $# -ge 2 ] && [ -n "$2" ] || bad_args "--tasks needs <ID,ID,...>"; TASKS="$2"; HAVE_TASKS=1; shift 2 ;;
    -*) bad_args "unknown argument: $1" ;;
    *) [ -z "$ATT_ARG" ] || bad_args "extra argument: $1"; ATT_ARG="$1"; shift ;;
  esac
done
[ -n "$ATT_ARG" ] || bad_args "missing <attempt_dir>"
[ "$HAVE_TASKS" -eq 0 ] || [ -n "$PLAN" ] || bad_args "--tasks needs --plan"
ID_RE='^[A-Za-z0-9]+(\.[A-Za-z0-9]+)*$'
TASK_LIST=""
if [ "$HAVE_TASKS" -eq 1 ]; then
  case "$TASKS" in ,*|*,|*,,*) bad_args "--tasks: empty ID in '$TASKS'" ;; esac
  TASK_LIST=$(printf '%s\n' "$TASKS" | tr ',' '\n')
  while IFS= read -r t; do
    printf '%s\n' "$t" | grep -Eq "$ID_RE" || bad_args "--tasks: not a task ID: '$t'"
  done <<<"$TASK_LIST"
fi

command -v jq >/dev/null 2>&1 || refuse "jq not found"
ATT=$(cd "$ATT_ARG" 2>/dev/null && pwd -P) || refuse "attempt dir not found: $ATT_ARG"
RUN=$(dirname "$ATT")
META="$ATT/meta.json"; RJ="$RUN/run.json"
[ -f "$META" ] || refuse "no meta.json in $ATT"
[ -f "$RJ" ] || refuse "no run.json in $RUN"
[ "$(jq -r '.is_git // false' "$RJ")" = "true" ] || refuse "not a git run"
DIR=$(jq -r '.dir // empty' "$RJ"); BRANCH=$(jq -r '.branch // empty' "$RJ"); START_SHA=$(jq -r '.start_sha // empty' "$RJ")
[ -n "$DIR" ] && [ -d "$DIR" ] || refuse "run dir from run.json not found: ${DIR:-none}"
DIR=$(cd "$DIR" && pwd -P)
# reset --hard acts on the whole worktree but clean -fd only below the cwd, so
# DIR must be the worktree root itself
TOP=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) || refuse "$DIR is not inside a git worktree"
TOP=$(cd "$TOP" && pwd -P)
[ "$TOP" = "$DIR" ] || refuse "run.json dir $DIR is not the worktree root ($TOP)"
if [ -n "$PLAN" ]; then [ -f "$PLAN" ] && [ -r "$PLAN" ] || refuse "plan not readable: $PLAN"; fi

# 1. --finish and --audit ran, in that order
FINISHED=$(jq -r '.finished // empty' "$META")
[ -n "$FINISHED" ] || refuse "the attempt is not finished; run codex-stop.sh (if needed) and codex-status.sh --finish first"
AUDIT_AT=$(jq -r '.last_audit.at // empty' "$RJ")
[ -n "$AUDIT_AT" ] || refuse "no audit recorded; run codex-status.sh --audit $RUN first"
if [ "$AUDIT_AT" \< "$FINISHED" ]; then refuse "the last audit ($AUDIT_AT) is older than --finish ($FINISHED); run codex-status.sh --audit $RUN again"; fi

# 2. the launcher's branch rules
CUR=$(git -C "$DIR" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
[ -n "$CUR" ] || refuse "$DIR is on a detached HEAD"
case "$CUR" in main|master) refuse "$DIR is on '$CUR'; a handover never touches main or master" ;; esac
[ "$CUR" = "$BRANCH" ] || refuse "$DIR is on '$CUR', but the run's branch is '${BRANCH:-none}'"

# 3. a leftover index.lock goes only when no git process works inside DIR
LOCK=$(git -C "$DIR" rev-parse --git-path index.lock)
case "$LOCK" in /*) ;; *) LOCK="$DIR/$LOCK" ;; esac
if [ -e "$LOCK" ]; then
  command -v lsof >/dev/null 2>&1 || refuse "index.lock exists and lsof is missing, so a live git process cannot be ruled out: $LOCK"
  BUSY=""
  while IFS= read -r p; do
    case "$p/" in "$DIR"/*) BUSY="$BUSY $p" ;; esac
  done <<EOF
$( { lsof -a -c git -d cwd -Fn 2>/dev/null || true; } | sed -n 's/^n//p')
EOF
  [ -z "$BUSY" ] || refuse "a git process is running inside $DIR (cwd:$BUSY), so $LOCK is live; wait for it to end"
  rm -f "$LOCK"
  echo "removed stale $LOCK" >&2
fi

# 4. the patch: staged + unstaged + untracked (ignored/excluded files are not included)
PRE=$(git -C "$DIR" write-tree 2>/dev/null) || refuse "cannot snapshot the index of $DIR (unmerged entries?)"
restore_index() { git -C "$DIR" read-tree "$PRE"; }
plan_error() { restore_index; echo "HANDOVER PLAN ERROR: $*" >&2; exit 3; }
PATCH="$RUN/codex-wip.patch"
if ! git -C "$DIR" add -A; then restore_index; refuse "git add -A failed in $DIR"; fi
if ! git -C "$DIR" diff --cached --binary HEAD > "$PATCH.tmp"; then
  rm -f "$PATCH.tmp"; restore_index; refuse "git diff failed in $DIR"
fi
mv -f "$PATCH.tmp" "$PATCH"

# 5. trailers, findings, plan tasks
RANGE="HEAD"; [ -z "$START_SHA" ] || RANGE="$START_SHA..HEAD"
LOG=$(git -C "$DIR" log --format='%(trailers:key=Plan-Task,valueonly)' "$RANGE" 2>/dev/null) \
  || plan_error "cannot read the commits $RANGE in $DIR"
TRAILERS=$(printf '%s\n' "$LOG" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | { grep -v '^$' || true; })
# numbered items after FINDINGS:, up to the next field label of the brief
# template (GOAL: WHY: CONTEXT: DO: DON'T: DONE WHEN: REPORT: ENVIRONMENT,
# FINAL REPORT, or a "<same ENVIRONMENT/FINAL REPORT block>" line). Other
# capitalised lines (NOTE: ...) are part of a finding.
FINDINGS=""
if [ -f "$ATT/brief.md" ]; then
  FINDINGS=$(awk '
    /^[[:space:]]*FINDINGS:/ { inf = 1; next }
    inf && (/^(GOAL|WHY|CONTEXT|DO|DON'"'"'T|DONE WHEN|REPORT):/ || /^(ENVIRONMENT|FINAL REPORT)([[:space:]]|$)/ || /^<same (ENVIRONMENT|FINAL REPORT)/) { inf = 0 }
    inf && /^[[:space:]]*[0-9]+[.)][[:space:]]/ { s = $0; sub(/^[[:space:]]*/, "", s); sub(/[.)].*/, "", s); print s + 0 }
  ' "$ATT/brief.md" | sort -n | uniq)
fi
has_line() { [ -n "$2" ] && printf '%s\n' "$2" | grep -qxF -- "$1"; }

IDS=""
if [ -n "$PLAN" ]; then
  # same heading rule as the subagent-driven-development task-brief script
  IDS=$(awk '
    /^```/ { infence = !infence; next }
    !infence && /^#+[ \t]+Task[ \t]/ {
      id = $0; sub(/^#+[ \t]+Task[ \t]+/, "", id)
      if (match(id, /^[A-Za-z0-9]+(\.[A-Za-z0-9]+)*/) && substr(id, 1, RLENGTH) ~ /[0-9]/) print substr(id, 1, RLENGTH)
    }' "$PLAN" | awk '!seen[$0]++')
  [ -n "$IDS" ] || plan_error "the plan has no '### Task <ID>' headings: $PLAN"
  if [ "$HAVE_TASKS" -eq 1 ]; then
    while IFS= read -r t; do
      has_line "$t" "$IDS" || plan_error "--tasks names $t, which is not a task in $PLAN"
    done <<<"$TASK_LIST"
  fi
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    case "$v" in
      fix-*)
        n="${v#fix-}"
        case "$n" in ''|*[!0-9]*) plan_error "trailer 'Plan-Task: $v' is not fix-<number>" ;; esac
        has_line "$((10#$n))" "$FINDINGS" || plan_error "trailer 'Plan-Task: $v' names no finding in $ATT/brief.md (FINDINGS: $(printf '%s' "$FINDINGS" | tr '\n' ' '))" ;;
      *)
        has_line "$v" "$IDS" || plan_error "trailer 'Plan-Task: $v' names no task in $PLAN"
        if [ "$HAVE_TASKS" -eq 1 ] && ! has_line "$v" "$TASK_LIST"; then
          plan_error "trailer 'Plan-Task: $v' is outside --tasks $TASKS"
        fi ;;
    esac
  done <<<"$TRAILERS"
fi

# 6. clean the worktree (never -x)
git -C "$DIR" reset -q --hard || { echo "HANDOVER FAILED: git reset --hard failed in $DIR; patch at $PATCH" >&2; exit 4; }
git -C "$DIR" clean -fdq || { echo "HANDOVER FAILED: git clean -fd failed in $DIR; patch at $PATCH" >&2; exit 4; }

# 7. what is still open
if [ -n "$IDS" ]; then
  while IFS= read -r id; do
    [ "$HAVE_TASKS" -eq 0 ] || has_line "$id" "$TASK_LIST" || continue
    has_line "$id" "$TRAILERS" || echo "UNTRAILERED $id"
  done <<<"$IDS"
fi
if [ -n "$FINDINGS" ]; then
  FIXED=$(printf '%s\n' "$TRAILERS" | sed -n 's/^fix-0*\([0-9][0-9]*\)$/\1/p')
  while IFS= read -r n; do
    has_line "$n" "$FIXED" || echo "OPEN_FINDING $n"
  done <<<"$FINDINGS"
fi
echo "HANDOVER OK patch=$PATCH bytes=$(wc -c < "$PATCH" | tr -d ' ')"
