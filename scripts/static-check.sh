#!/usr/bin/env bash
# Static checks: py_compile (.py), node --check (.js/.mjs), shellcheck (sh/bash scripts).
# Same command locally and in CI. Exits non-zero if any check fails or a tool is missing.
set -u
cd "$(dirname "$0")/.." || exit 1

fail=0
for tool in python3 node shellcheck; do
  command -v "$tool" >/dev/null || { echo "static-check: missing tool: $tool" >&2; fail=1; }
done
[ "$fail" -eq 0 ] || exit 1

roots=(plugins scripts)
skip=(-not -path '*/node_modules/*')

# Keep .pyc files out of the worktree.
PYTHONPYCACHEPREFIX=$(mktemp -d)
export PYTHONPYCACHEPREFIX
trap 'rm -rf "$PYTHONPYCACHEPREFIX"' EXIT

echo "== python: py_compile"
while IFS= read -r -d '' f; do
  python3 -m py_compile "$f" || { echo "FAIL: $f" >&2; fail=1; }
done < <(find "${roots[@]}" -type f -name '*.py' "${skip[@]}" -print0)

echo "== javascript: node --check"
while IFS= read -r -d '' f; do
  node --check "$f" || { echo "FAIL: $f" >&2; fail=1; }
done < <(find "${roots[@]}" -type f \( -name '*.js' -o -name '*.mjs' \) "${skip[@]}" -print0)

echo "== shell: shellcheck --severity=warning"
shell_files=()
while IFS= read -r -d '' f; do
  case "$f" in
    *.sh) shell_files+=("$f") ;;
    *) # extensionless file with an sh/bash shebang
      case "${f##*/}" in *.*) continue ;; esac
      # Accepts #!/bin/bash, #!/usr/bin/env sh, #! /bin/bash -e (CR stripped). Not env -S or zsh/dash.
      head -n1 "$f" | tr -d '\r' | grep -Eq '^#!.*([/ ](ba)?sh)( |$)' && shell_files+=("$f") ;;
  esac
done < <(find "${roots[@]}" -type f "${skip[@]}" -print0)

# An empty list means discovery broke; passing silently would hide every shell error.
[ "${#shell_files[@]}" -gt 0 ] || { echo "static-check: no shell files found" >&2; exit 1; }
shellcheck -x --severity=warning "${shell_files[@]}" || fail=1

if [ "$fail" -ne 0 ]; then
  echo "static-check: FAILED" >&2
  exit 1
fi
echo "static-check: OK (${#shell_files[@]} shell files)"
