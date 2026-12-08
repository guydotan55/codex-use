#!/usr/bin/env bash
# tests/test_preflight_usage.sh — codex-preflight.sh reports Codex usage.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "$0")/lib.sh"

NOW=1796000000
export CODEX_USE_NOW=$NOW

# A stub `codex` that answers every probe codex-preflight.sh makes.
bin=$(mk_tmp)/bin; mkdir -p "$bin"
cat > "$bin/codex" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  --version) echo "codex-cli 0.159.3" ;;
  "login status") echo "Logged in using ChatGPT" ;;
  "exec --help") cat <<'EOF'
Usage: codex exec [OPTIONS] [PROMPT]
  [PROMPT]  Initial instructions; or if `-` is used, read from stdin
  -c, --config <key=value>
  -i, --image <FILE>...
  -m, --model <MODEL>
  -s, --sandbox <SANDBOX_MODE>
      --dangerously-bypass-approvals-and-sandbox
      --skip-git-repo-check
      --ephemeral
      --json
  -o, --output-last-message <FILE>
EOF
  ;;
  "exec resume --help") cat <<'EOF'
Usage: codex exec resume [OPTIONS] [SESSION_ID] [PROMPT]
  [PROMPT]  Prompt. If `-` is used, read from stdin
  -c, --config <key=value>
  -i, --image <FILE>...
  -m, --model <MODEL>
      --dangerously-bypass-approvals-and-sandbox
      --skip-git-repo-check
      --json
  -o, --output-last-message <FILE>
EOF
  ;;
  *) echo "stub codex: unexpected: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$bin/codex"
export PATH="$bin:$PATH"

mkdir -p "$CODEX_HOME"
cat > "$CODEX_HOME/models_cache.json" <<'EOF'
{"client_version":"0.159.3","models":[{"slug":"m1","display_name":"M1","visibility":"list","priority":1,
 "default_reasoning_level":"medium","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]}]}
EOF

pre() { bash "$S/codex-preflight.sh" --no-refresh; }

CASE=usage_91_percent
CODEX_USE_SESSIONS=$(mk_tmp)/sessions; export CODEX_USE_SESSIONS
write_rollout "$CODEX_USE_SESSIONS/2026/12/08/rollout-2026-12-08T10-00-00-t1.jsonl" $((NOW-7200)) 91 $((NOW+3600)) 30 $((NOW+86400))
out=$(pre)
assert_eq "$(jq -r .ok <<<"$out")" true ".ok"
assert_eq "$(jq -r .usage.primary <<<"$out")" 91 ".usage.primary"
assert_eq "$(jq -r .usage.secondary <<<"$out")" unknown ".usage.secondary (30, 2 h old)"
assert_eq "$(jq -c '.usage | keys' <<<"$out")" '["primary","secondary"]' "usage keys (no source)"
pass

CASE=empty_sessions_unknown
CODEX_USE_SESSIONS=$(mk_tmp)/sessions; mkdir -p "$CODEX_USE_SESSIONS"; export CODEX_USE_SESSIONS
out=$(pre)
assert_eq "$(jq -r .ok <<<"$out")" true ".ok"
assert_eq "$(jq -c .usage <<<"$out")" '{"primary":"unknown","secondary":"unknown"}'
pass

CASE=failed_usage_read_is_a_warning
out=$(CODEX_USE_NOW=not-a-number bash "$S/codex-preflight.sh" --no-refresh)
assert_eq "$(jq -r .ok <<<"$out")" true ".ok"
assert_eq "$(jq -c .usage <<<"$out")" '{"primary":"unknown","secondary":"unknown"}'
assert_contains "$(jq -r '.warnings | join(" | ")' <<<"$out")" "usage"
pass

CASE=help_mentions_usage
assert_contains "$(bash "$S/codex-preflight.sh" --help)" "5-hour"
pass
