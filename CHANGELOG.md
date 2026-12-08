# Changelog

## 0.3.0 - unreleased

- Codex usage: new `codex-usage.sh` reads the 5-hour and weekly usage percent from Codex's own rollout files; preflight reports both (`usage` in its JSON), or `unknown` when there is no fresh reading.
- `codex-status.sh --terminal <attempt> --usage-stop <pct>` also ends the wait with `usage-high` when this run's usage reaches the value; a run ended by Codex's usage limit reports the outcome `limit-hit`.
- `codex-status.sh --audit <run> --refs heads,tags` compares only branches and tags; every audit is recorded as `last_audit` in `run.json`.
- New `codex-handover.sh`: saves Codex's uncommitted work as a patch, cleans the worktree and lists the plan tasks and findings that have no commit yet, so another builder can take over.
- Briefs: every commit carries a `Plan-Task: <ID>` trailer (fix rounds: `Plan-Task: fix-<n>`), and a DON'T line keeps messages, deploys, data changes outside the worktree and paid API calls for the user (reported as `NEEDS-APPROVAL: <step>`).
- Tests: `bash tests/run.sh` (no real Codex state is touched).

## 0.2.0 - 2026-10-14

- New verify step: after every build, Claude runs the commands under Codex's "How to verify" (or the project's own tests), and starts the app when there is one. Failures lead the report as `**FAILS: <command>**`, ahead of Codex's "Done".
- The brief asks Codex for "How to verify" as exact, runnable commands.
- The fix round is only done when every verify command passes.

## 0.1.0 - 2026-10-01

Initial public release.

- Preflight, launch, status and stop scripts for driving `codex exec` from Claude Code.
- Model and effort validated against Codex's model cache; effort clamped per model.
- Detached runs with start verification, state in `~/.codex-use/`, resume fix rounds.
- Build mode in a git worktree with a git-ref audit.
