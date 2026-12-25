---
name: codex-use
description: Launch and drive OpenAI Codex CLI from inside a Claude Code session for builds, fixes, repo reviews or research, with no approval or sandbox barriers, after asking which model and reasoning effort to use. Use whenever the user says codex, 'send to codex', 'build with codex', 'codex review', '/codex-use', or when an orchestrating workflow picks Codex as the worker for a big build. Also use for follow-up fix rounds on a finished Codex run and for 'is codex done?' / 'codex status' questions, including runs started in an earlier session.
---

# codex-use

Hand a task to Codex CLI (`codex exec`), verify it really started, wait without
blocking, and bring back a verified result. The user answers one dialog (model and
effort); everything else is derived or encoded in six scripts.

The scripts exist so the flags are never re-derived by hand. Each one encodes a
past failure: a nine-hour hang on stdin, sandbox walls that made Codex report
false blockers, an unchecked "building now", a model rejected mid-run. Use the
scripts, not a hand-written `codex exec` line. The story behind each choice is in
`references/lessons.md`; verified flags and event shapes are in
`references/cli-reference.md`.

Scripts (all have `--help`):

```
S=~/.claude/skills/codex-use/scripts   # adjust if you installed the skill elsewhere
$S/codex-preflight.sh                 # version, login, flag drift, models+efforts -> JSON
$S/codex-launch.sh ...                # builds + detaches a run or a resume, returns at once
$S/codex-status.sh <attempt>          # also --started, --terminal, --audit, --list, --finish
$S/codex-stop.sh <attempt>            # clean stop of one attempt
$S/codex-usage.sh                     # Codex 5-hour and weekly usage percent (or unknown)
$S/codex-handover.sh <attempt> ...    # save Codex's WIP as a patch, clean the tree, list open tasks
```

State is machine-local in `~/.codex-use/` (`runs/<run>/attempt-N/`, `runs.log`,
`active.json`, `last.json`). It is deliberately outside `~/.claude`, so config sync tools do not copy it
to other machines.

Does not cover: Claude subagent dispatch, reading old
Codex transcripts, or editing `~/.codex/config.toml` (never change it; every
setting is passed per run).

## Step 0. Entry conditions

- **Which mode.** Build mode (no sandbox) for building, fixing and research.
  Read-only mode only for "review / summarize / explain this repo": its sandbox
  also blocks the network, so research there fails silently. Research runs in
  build mode with "write nothing" in the brief's DON'T list.
- **Where.** Build mode runs inside a git worktree on a non-main branch, because
  the worktree, commit-per-task and the ref audit are the guardrails that make
  running without a sandbox acceptable. If the session is on `main`, create a worktree
  on a new branch first (`git worktree add ../<name> -b <name>`); the new
  worktree becomes `--dir`. The launcher
  refuses `main`, `master` and a detached HEAD in build mode.
- **One run per directory.** Run `$S/codex-status.sh --list`. If a run already
  targets this dir, tell the user and finish or stop that one first; the launcher
  refuses a second run there anyway.

## Step 1. Preflight

```
$S/codex-preflight.sh
```

It prints one JSON object and exits non-zero with `PREFLIGHT FAIL: <reason>` on
a hard failure. Relay the reason as is. The two common ones:

- **Not logged in.** Tell the user to run `codex login` in their own terminal (it is
  interactive). A file in `~/.codex` is not proof of a login; the script asks
  the CLI.
- **Flag missing.** The CLI changed. Stop and say which flag; the scripts need
  updating before any launch.

From the JSON keep `models` (slug, default_effort, max_effort, visibility),
`last`, `recent_models` and `usage`. A `warnings` entry about a stale cache means the
model list may be old; say so in the dialog. `usage.primary` is the 5-hour
window and `usage.secondary` the weekly one, each a whole percent or
`"unknown"` (no fresh reading: unknown never blocks a launch). When a percent is
known, say "Codex at N% (5-hour|weekly)" in the dialog.

## Step 2. Ask model and effort (one dialog)

One `AskUserQuestion` call with two questions, nothing else (if that tool is not available, ask both in one plain-text message). Sandbox mode is
derived (Step 0), the directory is the current worktree, and you write the brief.

- **Model** — four options:
  1. `last.model` labelled "(last used)",
  2. to 4. the next most recent from `recent_models`, then cache order
     (`visibility == "list"`, by priority) to fill up.
  Each option's description: "default <default_effort>, max <max_effort>". The
  tool's built-in Other takes any id. Validate the answer against `models[].slug`;
  for an unknown id re-ask once, listing the valid listed ids.
- **Effort** — `low`, `medium`, `high`, `xhigh` (every cached model supports
  these), Other for `max` or `ultra`. Do not re-ask when the effort exceeds the
  model's maximum: the launcher clamps it and prints `CLAMPED: ...`, and you
  mention that in the running line.

**Headless contract.** When no one can answer (a worker, a test, a scheduled
job), model and effort must come in the instructions you were given. The
launcher refuses to run without both; there is no silent default, because the
CLI default model has been rejected mid-run before.

## Step 3. Write the brief

Copy the template from `references/brief-template.md` into a file (the
session scratchpad is fine) and fill every field: GOAL, WHY, CONTEXT with
absolute paths, DO with one commit per task, DON'T, DONE WHEN, REPORT, then the
ENVIRONMENT and FINAL REPORT blocks unchanged except for `<dir>` and `<branch>`.
The template has variants for read-only, research and fix rounds. Codex cannot
see this conversation, so whatever it needs must be in the brief.

## Step 4. Launch

```
$S/codex-launch.sh --dir <abs worktree> --model <id> --effort <level> \
  --mode build|readonly --brief <file> [--slug <short-name>] [--image <file>]...
```

It validates the model, clamps the effort, snapshots refs and `start_sha`,
writes the registry, detaches Codex into its own session and returns within
about three seconds with `RUN_DIR=`, `ATTEMPT_DIR=`, `PID=`, `MODEL=`, `EFFORT=`
(and `CLAMPED:` if it clamped). Keep `RUN_DIR` and `ATTEMPT_DIR`; every later
step uses them. The exact command is in `<attempt>/command.txt` and the live
process's command line in `meta.json` (`live_command`).

## Step 5. Verify the launch (always)

Never say "Codex is running" before this step proves it. Arm a Monitor that
ends when Codex starts a turn, fails, or exits, capped at 90 s (write the
literal scripts path instead of `$S`, since the Monitor shell does not have it;
without a Monitor tool, poll the same command in a short loop):

```
Monitor  description: "codex start <slug>"   timeout_ms: 120000
command: end=$((SECONDS+90)); until $S/codex-status.sh --started '<attempt>'; do [ $SECONDS -ge $end ] && { echo "NO TURN AFTER 90s"; exit 1; }; sleep 2; done
```

Then run `$S/codex-status.sh <attempt>` once and report only what it shows:

- **state running, no errors** → "Codex is running: <codex says line>, thread
  <id>, run dir <RUN_DIR>." The "codex says" line is Codex's own record of model,
  effort and sandbox, not what was requested; if they differ, say so. Mention a
  clamp here.
- **errors (verbatim) or finished-failed** → show the error text exactly, plus
  the two known fixes: a rejected model id means pick another model, or update
  the CLI and re-login; an auth error means `codex login`. Offer to go back to
  Step 2. Do not silently retry with another model.
- **NO TURN AFTER 90s** → suspected hang. Show the stderr tail the status prints
  and offer `codex-stop.sh`.

## Step 6. Wait

Arm a Monitor on the terminal check. It costs nothing while Codex works:

```
Monitor  description: "codex done <slug>"   timeout_ms: 1800000
command: until $S/codex-status.sh --terminal '<attempt>' --usage-stop 90; do sleep 15; done
```

On expiry, re-arm the same Monitor. Use no foreground `sleep`. `--terminal`
fires on `turn.completed`, `turn.failed`, an `exit_code` file, or the process
gone (checked with its recorded start time so a reused pid is not mistaken for
the run). It prints one line:

- `TERMINAL <outcome> exit_code=<c> <attempt>`: the run is over. The outcome is
  `limit-hit` when an `error` or `turn.failed` event says "hit your usage
  limit" and the exit code is 1 (the same words in command output never count).
- `TERMINAL usage-high primary=<p> secondary=<s> <attempt>`: the run is still
  going, but this run's own Codex rollout shows the 5-hour or weekly usage at
  or above the `--usage-stop` value.

`usage-high`: a caller with no fallback tells the user 'Codex at N%' and re-arms the plain `--terminal` Monitor; a caller with a fallback follows it (guy-loop: Step 5). Only `limit-hit` and `turn.*` outcomes go to Step 7.

If the user asks "status?" mid-run, run `$S/codex-status.sh <attempt>`: elapsed,
last event, items done, commits since start, dirty files. Commits are the
trustworthy progress signal; the event stream is the second.

The run is detached and survives the end of this session. In a later session,
"codex status" starts with `$S/codex-status.sh --list`, which shows every
unreported run as running, finished-unreported or died; pick up at Step 7.

## Step 7. Finish

Keep this bounded: one diff read, plus the verify commands in item 4.

1. Read `<attempt>/last-message.md`. A missing file, a non-zero `exit_code`, or
   no `turn.completed` is a failure, whatever the message says. On
   `limit-hit`, say Codex ran out of usage and when it resets (the error text
   names the time). If the four
   FINAL REPORT headings are missing (for example Codex ended on a question),
   show the raw message and call it "no structured report".
2. In the worktree: `git log --oneline <start_sha>..HEAD` and
   `git diff --stat <start_sha>` (`start_sha` is in `run.json`). For a fix
   round, use the attempt's own `head_at_start` from its `meta.json` instead.
3. Git-ref audit: `$S/codex-status.sh --audit <run>`. It compares every ref in
   the main repository with the snapshot taken at launch. Any change other than
   the run's own branch is printed as `**BREACH**`; put it in bold at the top of
   the report. Another session working in the same repo also moves refs, so name
   the ref and let the user judge. A caller that shares the repo with other
   sessions (their fetches move `refs/remotes/*`, their stashes `refs/stash`)
   can run `--audit <run> --refs heads,tags` to compare only branches and tags.
   Every audit is recorded as `last_audit` in `run.json`.
4. Try the result (build mode, every attempt). Codex's "How to verify" is a
   claim, not proof: Codex wrote it and never had to show it passing.
   - In the worktree, run every command under "How to verify", exactly as
     written. If none is listed, run the project's own test command (from
     package.json, Makefile, pyproject or the README). If there is no runnable
     check at all, say "nothing to run" in the report; never skip silently.
   - If the change is an app (website, server, CLI), start it with your usual
     launch command or run skill and check the changed behavior once.
   - For each command, keep the exit code and the last lines of output.
   - Any failing command goes in bold at the top of the report as
     `**FAILS: <command>**` with the error line, above Codex's "Done". A failure
     outranks Codex's report: the work is not done, whatever "Done" says.
   - Never write "works", "passes" or "tested" without output from this item.
   Read-only and research runs skip this item.
5. `$S/codex-status.sh --finish <attempt>` writes the END line (exit, duration,
   tokens) and removes the run from `active.json`. It prints the outcome and
   whether the report is structured.
6. Report to the user: verify results first (each command and pass/fail), then
   Done / Not done / Assumptions from Codex's report, commits, files changed,
   duration, tokens, audit result. Flag every "Not done" item.

## Step 8. Review and one fix round

1. Optional but recommended: run one independent review of the worktree diff
   (for example `/code-review`, or a reviewer subagent) and announce it first.
   Give the reviewer the Step 7 verify results. Every failing verify command
   is a finding for the fix round, with or without a review.
2. If findings are worth fixing, write a fix brief (the fix-round variant in
   the template: findings with file and line, same ENVIRONMENT block) and launch
   a resume. Tell Codex to fix every instance of each finding's bug pattern, not
   only the flagged line:
   ```
   $S/codex-launch.sh --resume <RUN_DIR> --model <id> --effort <level> --brief <fix-brief>
   ```
   Codex continues the same thread, so it still has the code in context. It
   creates `attempt-2/`; repeat Steps 5 to 7 on that attempt. Read-only runs
   cannot be resumed (`codex exec resume` has no sandbox flag).
3. Verify the fix yourself: one diff read, and re-run every Step 7 verify
   command. The fix is done only when they all pass.
4. A second fix round is never automatic. Ask the user, naming what is still open,
   because unbounded review-fix loops are where Codex runs spiral. If the user
   approves another review, review only the diff since the last review.

## Step 9. Hand-off

Branch name, commits, how to verify, open items. Pushing and the PR are done by you when the user says so.
Codex never pushes.

## Stop

```
$S/codex-stop.sh <attempt>
$S/codex-status.sh --finish <attempt>
```

The stop script checks that the recorded pid is alive with its recorded start
time and that it leads its own process group (so the kill cannot reach this
Claude shell), sends TERM to the group, waits 10 s, then KILL, writes
`exit_code` 143, and prints the last commit and `git status --short`. Work after
Codex's last commit is lost, which is why the brief asks for a commit per task.

Changing model mid-run is not possible. Stop at a commit boundary, then
`--resume` with the new `--model`. Whether the thread really switches is read
from the "codex says" line in Step 5; report what it shows.

### Handing over to another builder

When a caller moves the rest of a build to another builder (for example on
`usage-high` or `limit-hit`), never clean the worktree by hand. Stop Codex,
close the attempt, audit, then hand over:

```
$S/codex-stop.sh <attempt>                 # skip if the attempt is already over
$S/codex-status.sh --finish <attempt>
$S/codex-status.sh --audit <run>           # a BREACH is handled as on a normal finish
$S/codex-handover.sh <attempt> --plan <plan file> [--tasks <ID,ID,...>]
```

The handover refuses (exit 1, nothing changed) unless `--finish` and then
`--audit` ran, the worktree is on the run's branch, and no git process is
working inside it. It writes Codex's uncommitted work (staged, unstaged and
new files) to `<run>/codex-wip.patch`, then `git reset --hard` and `git clean
-fd` (never `-x`, so ignored and excluded files stay). It prints `UNTRAILERED
<ID>` per plan task with no `Plan-Task:` commit, `OPEN_FINDING <n>` per fix-brief
finding with no `Plan-Task: fix-<n>` commit, and `HANDOVER OK`. A trailer that
names no plan task (or a task outside `--tasks`, the current slice) or an
unknown finding exits 3 with the patch kept and the index and working tree as
they were. Give the next builder the open tasks and findings, and the patch as
a reference for the half-finished one.
