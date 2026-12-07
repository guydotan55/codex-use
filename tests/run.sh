#!/usr/bin/env bash
# tests/run.sh — run every tests/test_*.sh (or the files given) in isolation.
# Each file gets a fresh temp dir with CODEX_USE_STATE, CODEX_HOME,
# CODEX_USE_SESSIONS and HOME pointed into it, so no real ~/.codex or
# ~/.codex-use is ever read or written. Exit 0 only when every file passes.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
files=("$@")
if [ ${#files[@]} -eq 0 ]; then
  for f in "$HERE"/test_*.sh; do files+=("$f"); done
fi

failed=()
for f in "${files[@]}"; do
  t=$(mktemp -d /tmp/codex-use-run.XXXXXX)
  t=$(cd "$t" && pwd -P)
  mkdir -p "$t/home" "$t/state" "$t/codex/sessions"
  echo "== $(basename "$f")"
  if env -u CODEX_USE_NOW \
       HOME="$t/home" CODEX_USE_STATE="$t/state" CODEX_HOME="$t/codex" \
       CODEX_USE_SESSIONS="$t/codex/sessions" GIT_CONFIG_NOSYSTEM=1 \
       TEST_TMP="$t" bash "$f"; then
    :
  else
    failed+=("$(basename "$f")")
  fi
  rm -rf "$t"
done

if [ ${#failed[@]} -gt 0 ]; then
  echo "FAILED: ${failed[*]}"
  exit 1
fi
echo "ALL TESTS PASSED (${#files[@]} files)"
