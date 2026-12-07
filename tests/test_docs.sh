#!/usr/bin/env bash
# tests/test_docs.sh — brief rules, SKILL.md text, --help on every script, repo hygiene.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

BT="$ROOT/references/brief-template.md"
SK="$ROOT/SKILL.md"
has() { grep -qF -- "$2" "$1" || fail "missing from $(basename "$1"): $2"; }
count() { grep -cF -- "$2" "$1" || true; }

DONT="No messages to anyone (chat, email, SMS, posts), no deploys, no deleting or migrating data outside the worktree, no paid API calls. Leave such a task undone and report it under Not done as \"NEEDS-APPROVAL: <step>\"."
COMMIT="Commit after every task. Put every trailer in the message's final block: git commit -m '<type>(<scope>): <summary>' --trailer 'Plan-Task: <task ID>' --trailer 'Co-Authored-By: codex <noreply@openai.com>'. Plan-driven builds: one commit per plan task; the ID comes from the plan's \"### Task <ID>\" heading. Research and other briefs: drop the Plan-Task trailer."
FIX="one commit per finding: git commit -m '<summary>' --trailer 'Plan-Task: fix-<n>' --trailer 'Co-Authored-By: codex <noreply@openai.com>' (n = the finding's number below)"
MONITOR="command: until \$S/codex-status.sh --terminal '<attempt>' --usage-stop 90; do sleep 15; done"
RULE="\`usage-high\`: a caller with no fallback tells the user 'Codex at N%' and re-arms the plain \`--terminal\` Monitor; a caller with a fallback follows it (guy-loop: Step 5). Only \`limit-hit\` and \`turn.*\` outcomes go to Step 7."

CASE=brief_template_rules
has "$BT" "$DONT"
assert_eq "$(count "$BT" "$DONT")" 2 "DON'T line in the template and the fix-round variant"
has "$BT" "$COMMIT"
has "$BT" "$FIX"
grep -qF 'trailer "Co-Authored-By: codex <noreply@openai.com>".' "$BT" && fail "old commit line still there"
pass

CASE=skill_md_text
has "$SK" "$MONITOR"
has "$SK" "$RULE"
for w in --usage-stop codex-handover.sh codex-usage.sh "--refs heads,tags" limit-hit "Codex at N% (5-hour|weekly)"; do has "$SK" "$w"; done
pass

CASE=readme_and_reference
has "$ROOT/README.md" "codex-usage.sh"
has "$ROOT/README.md" "codex-handover.sh"
grep -qiF "four scripts" "$ROOT/README.md" "$SK" && fail "a 'four scripts' mention is left"
has "$ROOT/references/cli-reference.md" '"rate_limits"'
has "$ROOT/references/cli-reference.md" "hit your usage limit"
has "$ROOT/CHANGELOG.md" "## 0.3.0"
pass

CASE=every_script_has_help
for f in "$ROOT"/scripts/*.sh; do
  rc=0; out=$(bash "$f" --help 2>&1) || rc=$?
  assert_eq "$rc" 0 "$(basename "$f") --help exit"
  assert_contains "$out" "Usage"
done
pass

CASE=public_repo_hygiene
# built by concatenation so this file never matches itself (tests/ is excluded anyway)
PRIV='/Us''ers/|@g\.us|@s\.whats''app\.net|97''2[0-9]{9}'
hits=$(git -C "$ROOT" grep -nE "$PRIV" -- ':!tests/' || true)
assert_eq "$hits" "" "private patterns outside tests/"
pass
