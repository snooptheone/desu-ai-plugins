#!/usr/bin/env bash
# Hook evals for the desustack plugin. Needs bash, python3 and jq. No network, no Claude Code.
# Each hook gets a JSON event on stdin; we check what it prints. HOME points at a temp dir.
set -u

SECTIONS=(hooks-write-guard bash-guard quiet-output premise-guard implement-review-gate mattpocock-plugin-fallback advisor-leak-audit skills-lint runner-cli grill-ui)
SLOW=grill-ui # the one section the hooks alias leaves out

targets() { printf '%s\n' "${SECTIONS[@]}" "hooks (alias: every section except $SLOW)"; }

usage() {
  cat <<U
usage: run.sh [--list] [-h|--help] [filter ...]
  no filter     run every section (the full suite: run it before a PR)
  filter        substring of a section name; several filters are OR-matched
  hooks         alias for every section except $SLOW (fast inner loop)
targets:
U
  targets | sed 's/^/  /'
}

# Parse the arguments before any setup: --list, --help and bad input run no tests.
filters=()
for arg in "$@"; do
  case "$arg" in
    --list) targets; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    -*) printf 'unknown flag: %s\n' "$arg" >&2; usage >&2; exit 2 ;;
    '') printf 'empty filter\n' >&2; usage >&2; exit 2 ;;
    *) filters+=("$arg") ;;
  esac
done
want=" " # selected sections, space-separated (no associative array: macOS ships bash 3.2)
for f in ${filters[@]+"${filters[@]}"}; do
  hit=0
  for s in "${SECTIONS[@]}"; do
    if { [ "$f" = hooks ] && [ "$s" != "$SLOW" ]; } || { [ "$f" != hooks ] && [[ "$s" == *"$f"* ]]; }; then want="$want$s "; hit=1; fi
  done
  [ "$hit" -eq 1 ] || { printf 'no section matches: %s\n' "$f" >&2; usage >&2; exit 2; }
done

H="$(cd "$(dirname "${BASH_SOURCE[0]}")/../hooks" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# Put the real node first on PATH, found before HOME changes: a version-manager shim fails under a fake HOME.
NODE="$(node -p process.execPath 2>/dev/null)" && PATH="$(dirname "$NODE"):$PATH"
export HOME="$T/home"
unset XDG_STATE_HOME CLAUDE_CONFIG_DIR
mkdir -p "$HOME/.claude"

pass=0
fail=0

check() { # name, ok(0/1), output
  if [ "$2" -eq 0 ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n     output: %s\n' "$1" "$(printf '%s' "$3" | cut -c1-200)"
  fi
}

run() { python3 "$H/$1" 2>&1; } # event on stdin

bash_event() { # command [cwd] [transcript_path]
  # the command goes in on stdin: a 300 KB --arg would hit the kernel's per-argument limit
  printf '%s' "$1" | jq -Rsc --arg d "${2:-/tmp}" --arg t "${3:-}" \
    '{tool_name:"Bash",cwd:$d,transcript_path:$t,session_id:"s1",tool_input:{command:.}}'
}

deny() { # name, hook, event
  local out
  out="$(printf '%s' "$3" | run "$2")"
  case "$out" in *'"permissionDecision": "deny"'*) check "$1" 0 "$out" ;; *) check "$1" 1 "$out" ;; esac
}

allow() { # name, hook, event
  local out
  out="$(printf '%s' "$3" | run "$2")"
  [ -z "$out" ] && check "$1" 0 "$out" || check "$1" 1 "$out"
}

no_deny() { # name, hook, event: the hook may warn, but must neither deny nor crash
  local out
  out="$(printf '%s' "$3" | run "$2")"
  case "$out" in *'"permissionDecision"'*|*Traceback*) check "$1" 1 "$out" ;; *) check "$1" 0 "$out" ;; esac
}

contains() { # name, hook, event, text
  local out
  out="$(printf '%s' "$3" | run "$2")"
  case "$out" in *"$4"*) check "$1" 0 "$out" ;; *) check "$1" 1 "$out" ;; esac
}

say() { printf '%s\n' "$2" >> "$1"; } # transcript line
typed() { jq -nc --arg c "$2" '{type:"user",message:{content:$c}}' >> "$1"; }
skill_call() { jq -nc --arg s "$2" '{type:"assistant",message:{content:[{type:"tool_use",name:"Skill",input:{skill:$s}}]}}' >> "$1"; }
stopped() { jq -nc --arg e "${2:-}" '{type:"system",subtype:"stop_hook_summary",hookErrors:(if $e=="" then [] else [$e] end)}' >> "$1"; }
implement() { skill_load "$1" "$HOME/.claude/skills/implement"; }
review() { skill_load "$1" "$HOME/.claude/skills/code-review"; }
git_run() { # file command [is_error]
  jq -nc --arg c "$2" '{type:"assistant",message:{content:[{type:"tool_use",id:"c1",name:"Bash",input:{command:$c}}]}}' >> "$1"
  jq -nc --argjson e "${3:-false}" --arg o "${4:-}" '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"c1",is_error:$e,content:$o}]}}' >> "$1"
}
skill_load() { # file folder [isMeta]
  jq -nc --arg c "Base directory for this skill: $2"$'\n\nbody' --argjson m "${3:-true}" \
    '{type:"user",isMeta:$m,message:{content:[{type:"text",text:$c}]}}' >> "$1"
}
stop_event() { jq -nc --arg t "$1" --argjson a "${2:-false}" --arg w "${3:-}" '{hook_event_name:"Stop",transcript_path:$t,stop_hook_active:$a,cwd:$w}'; }
case_() { c="$T/case-$1.jsonl"; : > "$c"; [ -n "${2:-}" ] && cat "$2" >> "$c"; } # sets $c, optionally copying a base
blocked() { # name, event
  local out
  out="$(printf '%s' "$2" | run $G)"
  case "$out" in *'"decision": "block"'*) check "$1" 0 "$out" ;; *) check "$1" 1 "$out" ;; esac
}

mkdir -p "$HOME/.agents/skills/implement" "$HOME/.agents/skills/code-review" "$HOME/.claude/skills"
ln -s "$HOME/.agents/skills/implement" "$HOME/.claude/skills/implement"
ln -s "$HOME/.agents/skills/code-review" "$HOME/.claude/skills/code-review"
lock() { # source of implement, source of code-review
  jq -nc --arg i "$1" --arg r "$2" '{skills:{implement:{source:$i},"code-review":{source:$r}}}' > "$HOME/.agents/.skill-lock.json"
}
m=mattpocock/skills
lock $m $m

sec_hooks_write_guard() {
# --- hooks-write-guard
G=hooks-write-guard.py
deny  "write-guard: rm in hooks dir"          $G "$(bash_event 'rm ~/.claude/hooks/x.py')"
deny  "write-guard: redirect into hooks dir"  $G "$(bash_event 'echo x > ~/.claude/hooks/x.py')"
allow "write-guard: read of hooks dir"        $G "$(bash_event 'cat ~/.claude/hooks/x.py')"
allow "write-guard: plugin hooks.json copy"   $G "$(bash_event 'cp a.json plugins/x/.claude-plugin/hooks.json')"
allow "write-guard: rm elsewhere"             $G "$(bash_event 'rm /tmp/x')"
allow "write-guard: ignores non-Bash"         $G '{"tool_name":"Read","tool_input":{"file_path":"/x"}}'
no_deny "write-guard: fails open on empty stdin" $G ''
no_deny "write-guard: fails open on null"        $G 'null'
out="$(printf '%s' "$(bash_event 'rm /x/cfg/hooks/a.py')" | CLAUDE_CONFIG_DIR=/x/cfg run $G)"
case "$out" in *'"permissionDecision": "deny"'*) check "write-guard: custom CLAUDE_CONFIG_DIR is guarded" 0 "" ;; *) check "write-guard: custom CLAUDE_CONFIG_DIR is guarded" 1 "$out" ;; esac
out="$(printf '%s' "$(bash_event 'rm /x/other/hooks/a.py')" | CLAUDE_CONFIG_DIR=/x/cfg run $G)"
[ -z "$out" ] && check "write-guard: other dirs stay free with a custom config dir" 0 "" || check "write-guard: other dirs stay free with a custom config dir" 1 "$out"

}

sec_bash_guard() {
# --- bash-guard
G=bash-guard.py
deny  "bash-guard: cd down"                   $G "$(bash_event 'cd /usr && ls')"
allow "bash-guard: cd to an ancestor"         $G "$(bash_event 'cd /tmp' /tmp/a/b)"
allow "bash-guard: cd in a subshell"          $G "$(bash_event '( cd /usr && ls )')"
deny  "bash-guard: rtk cd down"               $G "$(bash_event 'rtk cd /usr && ls')"
deny  "bash-guard: find /"                    $G "$(bash_event 'find / -name x')"
allow "bash-guard: find / with maxdepth"      $G "$(bash_event 'find / -maxdepth 1')"
deny  "bash-guard: pkill -f without bracket"  $G "$(bash_event 'pkill -f node')"
allow "bash-guard: pkill -f with bracket"     $G "$(bash_event "pkill -f '[n]ode'")"
deny  "bash-guard: --root /"                  $G "$(bash_event 'npx vitest run --root /')"
allow "bash-guard: quoted text is ignored"    $G "$(bash_event 'git commit -m "no cd /usr here"')"
deny  "bash-guard: gh issue view --comments"     $G "$(bash_event 'gh issue view 12 --comments')"
deny  "bash-guard: gh pr view -c"                $G "$(bash_event 'gh pr view 3 -c')"
allow "bash-guard: gh pr view plain"             $G "$(bash_event 'gh pr view 3')"
allow "bash-guard: gh issue view plain"          $G "$(bash_event 'gh issue view 12')"
allow "bash-guard: gh view --comments --json"    $G "$(bash_event 'gh issue view 12 --comments --json comments')"
allow "bash-guard: gh issue view with --json"    $G "$(bash_event 'gh issue view 12 --json body')"
allow "bash-guard: gh pr view --web"             $G "$(bash_event 'gh pr view 3 --web')"
allow "bash-guard: gh issue view --json=fields"  $G "$(bash_event 'gh issue view 12 --json=body')"
allow "bash-guard: gh pr view -w"                $G "$(bash_event 'gh pr view 3 -w')"
deny  "bash-guard: rtk gh issue view --comments" $G "$(bash_event 'rtk gh issue view 12 --comments')"
allow "bash-guard: gh issue list"                $G "$(bash_event 'gh issue list')"
allow "bash-guard: plain command"             $G "$(bash_event 'ls -la')"
allow "bash-guard: && inside quotes is text"  $G "$(bash_event 'echo "x && cd /usr && y"')"
deny  "bash-guard: real && after quoted text" $G "$(bash_event 'echo "a && b" && cd /usr')"
allow "bash-guard: subshell cd with quotes"   $G "$(bash_event '( cd /usr && echo "a; b" )')"
big="$(head -c 300000 /dev/zero | tr '\0' a)"
allow "bash-guard: skips a 300 KB command"    $G "$(bash_event "cd /usr && echo $big")"
no_deny "bash-guard: empty stdin"             $G ''
hd_script=$'cat > install.sh <<\'EOF\'\ncd /opt/app\nfind / -name x\nEOF'
allow "bash-guard: heredoc body is text"           $G "$(bash_event "$hd_script")"
allow "bash-guard: heredoc, then a plain command"  $G "$(bash_event "$hd_script"$'\nls')"
deny  "bash-guard: real cd after a heredoc"        $G "$(bash_event "$hd_script"$'\ncd /usr')"

}

sec_quiet_output() {
# --- quiet-output
G=quiet-output.py
contains "quiet-output: wraps npm test"       $G "$(bash_event 'npm test')" '"updatedInput"'
allow    "quiet-output: leaves a pipe alone"  $G "$(bash_event 'npm test | tail -5')"
allow    "quiet-output: leaves ls alone"      $G "$(bash_event 'ls')"
allow    "quiet-output: ignores a null event" $G 'null'
allow    "quiet-output: ignores null tool_input" $G '{"tool_name":"Bash","tool_input":null}'
if command -v make > /dev/null; then # run the rewritten command: exit code and error text must survive
  wrapped="$(printf '%s' "$(bash_event 'make -f /nonexistent')" | python3 "$H/$G" | jq -r '.hookSpecificOutput.updatedInput.command')"
  out="$(bash -c "$wrapped" 2>&1)"
  rc=$?
  [ "$rc" -eq 2 ] && check "quiet-output: wrapped command keeps its exit code" 0 "" || check "quiet-output: wrapped command keeps its exit code" 1 "rc=$rc"
  case "$out" in *'No such file'*) check "quiet-output: wrapped command shows the error" 0 "" ;; *) check "quiet-output: wrapped command shows the error" 1 "$out" ;; esac
fi

}

sec_premise_guard() {
# --- premise-guard
G=premise-guard.py
fail_event() { jq -nc --arg c "$1" '{tool_name:"Bash",session_id:"s1",hook_event_name:"PostToolUseFailure",tool_input:{command:$c}}'; }
ok_event()   { jq -nc --arg c "$1" '{tool_name:"Bash",session_id:"s1",hook_event_name:"PostToolUse",tool_input:{command:$c}}'; }
allow    "premise-guard: 1st failure"         $G "$(fail_event 'pytest -x')"
allow    "premise-guard: 2nd failure"         $G "$(fail_event 'pytest -x')"
contains "premise-guard: 3rd failure warns"   $G "$(fail_event 'pytest -x')" 'principle-attack-the-premise'
allow    "premise-guard: success resets"      $G "$(ok_event 'pytest -x')"
allow    "premise-guard: 1st failure again"   $G "$(fail_event 'pytest -x')"
if [ -n "$(find "$HOME/.claude/state/desustack" -name '*.json' 2>/dev/null | head -1)" ]; then
  check "premise-guard: state file exists while a gate is failing" 0 ""
else
  check "premise-guard: state file exists while a gate is failing" 1 "no state file"
fi
allow    "premise-guard: success clears the state" $G "$(ok_event 'pytest -x')"
if [ -z "$(find "$HOME/.claude/state/desustack" -name '*.json' 2>/dev/null | head -1)" ]; then
  check "premise-guard: state file removed when clean" 0 ""
else
  check "premise-guard: state file removed when clean" 1 "state file left behind"
fi
printf '%s' "$(fail_event 'pytest -x')" | CLAUDE_CONFIG_DIR="$T/cfg" run $G > /dev/null
if [ -n "$(find "$T/cfg/state/desustack" -name '*.json' 2>/dev/null | head -1)" ]; then
  check "premise-guard: state follows CLAUDE_CONFIG_DIR" 0 ""
else
  check "premise-guard: state follows CLAUDE_CONFIG_DIR" 1 "no state under the custom dir"
fi
for _ in 1 2 3; do # a gate word inside a commit message must not count as a gate
  out="$(printf '%s' "$(fail_event 'git commit -m "fix tsc errors"')" | run $G)"
  [ -z "$out" ] || break
done
[ -z "$out" ] && check "premise-guard: a gate word inside quotes is not a gate" 0 "" || check "premise-guard: a gate word inside quotes is not a gate" 1 "$out"

}

sec_implement_review_gate() {
# --- implement-review-gate
G=implement-review-gate.py
case_ armed; armed="$c"; implement "$c"
allow   "gate: implement without a commit may stop"      $G "$(stop_event "$c")"
case_ 'done' "$armed"; git_run "$c" 'git commit -m x'; done_="$c"
blocked "gate: commit after implement, no review"        "$(stop_event "$c")"
contains "gate: second stop only warns"                  $G "$(stop_event "$c" true)" 'systemMessage'
case "$(printf '%s' "$(stop_event "$c" true)" | run $G)" in *'"decision"'*) check "gate: second stop does not block" 1 "" ;; *) check "gate: second stop does not block" 0 "" ;; esac
case_ after "$done_"; review "$c"; ok="$c"
allow   "gate: review after the commit counts"           $G "$(stop_event "$c")"
case_ before "$armed"; review "$c"; git_run "$c" 'git commit -m x'
allow   "gate: review before the commit counts"          $G "$(stop_event "$c")"
case_ failed "$armed"; git_run "$c" 'git commit -m x' true
allow   "gate: a failed commit does not count"           $G "$(stop_event "$c")"
case_ early; git_run "$c" 'git commit -m x'; implement "$c"
allow   "gate: a commit before implement does not count" $G "$(stop_event "$c")"
case_ nobody; git_run "$c" 'git commit -m x'
allow   "gate: a commit without implement is free"       $G "$(stop_event "$c")"

# a commit is judged by the first Stop after it
case_ next "$done_"; stopped "$c"
allow   "gate: an already judged commit does not block again" $G "$(stop_event "$c")"
case_ reblock "$done_"; stopped "$c" 'The implement skill requires a code review, and this session'
blocked "gate: the Stop it blocked has not judged the commit" "$(stop_event "$c")"
case_ other "$done_"; stopped "$c" 'some other hook failed'
allow   "gate: another hook's error still ends the turn"  $G "$(stop_event "$c")"
case_ compact "$done_"; typed "$c" 'This session is being continued'; typed "$c" '<task-notification>done</task-notification>'
blocked "gate: compaction or a notification mid-turn keeps the commit" "$(stop_event "$c")"
case_ later "$armed"; review "$c"; stopped "$c"; git_run "$c" 'git commit -m x'
allow   "gate: a review with no commit yet carries to the next turn" $G "$(stop_event "$c")"

# a fix commit after a review that cannot change behavior needs no new review
R="$T/repo"; mkdir -p "$R/src" "$R/tests" "$R/docs"
put() { cat > "$R/$1"; }
rgit() { git -C "$R" -c user.name=t -c user.email=t@t "$@"; }
edit() { sed "$2" "$R/$1" > "$T/x" && cp "$T/x" "$R/$1"; } # file, sed script
rgit init -q
put src/a.py <<'X'
"""mod doc."""
# note
def f(x):
    """f doc."""
    return x + 1
X
put src/b.mjs <<'X'
// note
export const f = (x) => x + 1;
const t = `
// inside template
`;
X
put src/c.sh <<'X'
#!/bin/sh
# note
echo hi
cat <<EOF
# inside heredoc
EOF
X
echo 1 > "$R/tests/t.py"; echo 1 > "$R/docs/x.txt"; echo 1 > "$R/README.md"; echo 1 > "$R/src/d.txt"
rgit add -A; rgit commit -qm base
case_ ticket2 "$ok"; stopped "$c"; git_run "$c" 'git commit -m y' false "[main $(rgit rev-parse --short HEAD)] y"
blocked "gate: a review covers one judged commit, not the whole session" "$(stop_event "$c" false "$R")"
case_ judged "$armed"; git_run "$c" 'git commit -m feature'; review "$c"; stopped "$c"; judged="$c"
fix() { # name; the files are already edited: commit them, then build the transcript with that fix commit
  rgit add -A; rgit commit -qm fix
  case_ "fix-$1" "$judged"; git_run "$c" 'git commit -m fix' false "[main $(rgit rev-parse --short HEAD)] fix"
}
echo 2 > "$R/tests/t.py"; fix tests
allow   "gate: a tests-only fix after a review passes"    $G "$(stop_event "$c" false "$R")"
echo 2 > "$R/docs/x.txt"; fix docs
allow   "gate: a docs-only fix after a review passes"     $G "$(stop_event "$c" false "$R")"
echo 2 > "$R/README.md"; fix md
allow   "gate: a Markdown-only fix after a review passes" $G "$(stop_event "$c" false "$R")"
edit src/a.py 's/# note/# better note/'; fix pycomment
allow   "gate: a .py comment-only fix passes"             $G "$(stop_event "$c" false "$R")"
edit src/a.py 's/f doc/f docs, reworded/'; fix pydoc
allow   "gate: a docstring-only fix passes"               $G "$(stop_event "$c" false "$R")"
edit src/b.mjs 's|// note|// better note|'; fix mjscomment
allow   "gate: a .mjs comment-only fix passes"            $G "$(stop_event "$c" false "$R")"
edit src/c.sh 's|# note|# better note|'; fix shcomment
allow   "gate: a .sh comment-only fix passes"             $G "$(stop_event "$c" false "$R")"
edit src/a.py 's/# better note/# again/; s/x + 1/x + 2/'; fix mixed
blocked "gate: a comment plus a logic change blocks"      "$(stop_event "$c" false "$R")"
edit src/b.mjs 's/(x)/(y)/'; fix mjsrename
blocked "gate: a rename in code blocks"                   "$(stop_event "$c" false "$R")"
edit src/b.mjs 's/inside template/inside the template/'; fix template
blocked "gate: a comment-looking line inside a template literal is code" "$(stop_event "$c" false "$R")"
edit src/c.sh 's/inside heredoc/inside the heredoc/'; fix heredoc
blocked "gate: a comment-looking line inside a heredoc is code" "$(stop_event "$c" false "$R")"
printf '/* c */ x = 1;\n' >> "$R/src/b.mjs"; rgit add -A; rgit commit -qm blk; edit src/b.mjs 's|x = 1;|x = 2;|'; fix mjsblock
blocked "gate: code sharing a line with a block comment is code" "$(stop_event "$c" false "$R")"
printf '/* a */ y = 1; /* b */\n' >> "$R/src/b.mjs"; rgit add -A; rgit commit -qm blk2; edit src/b.mjs 's|y = 1;|y = 2;|'; fix mjsblock2
blocked "gate: code between two block comments on one line is code" "$(stop_event "$c" false "$R")"
printf '/* a\n   b */\n' >> "$R/src/b.mjs"; rgit add -A; rgit commit -qm ml; edit src/b.mjs 's|   b \*/|   better b */|'; fix mjsmultiline
allow   "gate: a multi-line block comment edit passes"    $G "$(stop_event "$c" false "$R")"
printf 'echo "\n# in a string\n"\n' >> "$R/src/c.sh"; rgit add -A; rgit commit -qm q; edit src/c.sh 's|# in a string|# in a changed string|'; fix shquote
blocked "gate: a # line in a quoted shell string is code" "$(stop_event "$c" false "$R")"
echo 2 > "$R/src/d.txt"; fix unknown
blocked "gate: an unknown file type counts as code"       "$(stop_event "$c" false "$R")"
echo 3 > "$R/tests/t.py"; echo 3 > "$R/src/d.txt"; fix tests_and_unknown
blocked "gate: tests plus an unknown file count as code"  "$(stop_event "$c" false "$R")"
echo 4 > "$R/tests/t.py"; fix nonrepo
allow   "gate: a git error fails open"                    $G "$(stop_event "$c" false "$T")"
hashless() { # name, then the commit counts: the output has no `[branch sha]` line, as under `rtk git commit -q`
  case_ "hashless-$1" "$judged"; git_run "$c" 'git commit -m fix' false "ok"
}
echo 6 > "$R/tests/t.py"; rgit add -A; rgit commit -qm t; hashless tests
allow   "gate: a hashless commit is judged by HEAD (tests only)" $G "$(stop_event "$c" false "$R")"
git_run "$c" 'git commit -m fix2' false "ok"
blocked "gate: two hashless commits: the older one cannot be told apart, so code" "$(stop_event "$c" false "$R")"
edit src/a.py 's/x + 2/x + 3/'; rgit add -A; rgit commit -qm code; codesha="$(rgit rev-parse --short HEAD)"; hashless code
blocked "gate: a hashless commit is judged by HEAD (code)" "$(stop_event "$c" false "$R")"
hashless judged; stopped "$c"
git_run "$c" 'git commit -m fix2' false "[main $(rgit rev-parse --short HEAD)] x"
blocked "gate: a judged hashless commit is not reclassified by a later HEAD" "$(stop_event "$c" false "$R")"
hashless reviewed; review "$c"; stopped "$c"
git_run "$c" 'git commit -m next' false "[main $codesha] next"
blocked "gate: a review that covered a hashless commit does not cover a later commit" "$(stop_event "$c" false "$R")"
hashless blocked-then-skipped
jq -nc '{subtype:"stop_hook_summary",hookErrors:["The implement skill requires a code review"]}' >> "$c"
stopped "$c"
echo 8 > "$R/tests/t.py"; rgit add -A; rgit commit -qm t8
git_run "$c" 'git commit -m fix2' false "[main $(rgit rev-parse --short HEAD)] fix2"
blocked "gate: a hashless commit that blocked a Stop drops covered even after a later judged Stop" "$(stop_event "$c" false "$R")"
chmod +x "$R/src/a.py"; fix mode
blocked "gate: a mode change is code"                     "$(stop_event "$c" false "$R")"
{ printf '#!/usr/bin/env python3\n'; cat "$R/src/a.py"; } > "$T/x"; cp "$T/x" "$R/src/a.py"; rgit add -A; rgit commit -qm shebang
edit src/a.py '1s/python3/python2/'; fix shebang
blocked "gate: a shebang change in .py is code"           "$(stop_event "$c" false "$R")"
echo 7 > "$R/tests/t.py"; rgit add -A; rgit commit -qm t7
case_ hashless-sub "$judged"; d="${c%.jsonl}/subagents"; mkdir -p "$d"; git_run "$d/agent-1.jsonl" 'git commit -m fix' false "ok"
blocked "gate: a hashless subagent commit is code, HEAD says nothing of its worktree" "$(stop_event "$c" false "$R")"
echo 5 > "$R/tests/t.py"; rgit add -A; rgit commit -qm t
case_ unreviewed "$armed"; git_run "$c" 'git commit -m fix' false "[main $(rgit rev-parse --short HEAD)] fix"
blocked "gate: a tests-only commit with no review blocks" "$(stop_event "$c" false "$R")"
case_ lost "$armed"; git_run "$c" 'git commit -m feature'; review "$c"; stopped "$c"
git_run "$c" 'git commit -m feature2' false "[main $codesha] x"; stopped "$c"; git_run "$c" 'git commit -m fix' false "[main $(rgit rev-parse --short HEAD)] fix"
blocked "gate: a commit left unreviewed by a judged Stop is not covered by an older review" "$(stop_event "$c" false "$R")"
# real `rtk 1.3.0 git commit` prints `ok <sha>`; the hash is there, so HEAD is never consulted
rtk_commit() { rgit add -A; rgit commit -qm rtk; git_run "$c" 'rtk git commit -m rtk' false "ok $(rgit rev-parse --short HEAD)"; }
case_ rtk-exempt "$judged"; echo 20 > "$R/tests/t.py"; rtk_commit; echo 20 > "$R/docs/x.txt"; rtk_commit
allow   "gate: two exempt commits under rtk (ok <sha>) after a review pass" $G "$(stop_event "$c" false "$R")"
case_ rtk-code "$judged"; echo 20 > "$R/tests/t.py"; rtk_commit; edit src/a.py 's/x + 3/x + 4/'; rtk_commit
blocked "gate: an unreviewed code commit under rtk (ok <sha>) blocks" "$(stop_event "$c" false "$R")"

# subagents write their own transcript next to the session's
case_ sub "$armed"; main="$c"; d="${c%.jsonl}/subagents/workflows"; mkdir -p "$d"; git_run "$d/agent-1.jsonl" 'git commit -m x'
blocked "gate: a subagent commit counts"                 "$(stop_event "$main")"
review "$main"
allow   "gate: a review covers a subagent commit"        $G "$(stop_event "$main")"
case_ subtime; typed "$c" 'x'; main="$c"
jq -nc --arg c "Base directory for this skill: $HOME/.claude/skills/implement" '{type:"user",isMeta:true,timestamp:"2026-01-02T00:00:00Z",message:{content:$c}}' >> "$main"
d="${main%.jsonl}/subagents"; mkdir -p "$d"
jq -nc '{type:"assistant",timestamp:"2026-01-01T00:00:00Z",message:{content:[{type:"tool_use",id:"s1",name:"Bash",input:{command:"git commit -m x"}}]}}' > "$d/agent-1.jsonl"
jq -nc '{type:"user",timestamp:"2026-01-01T00:00:01Z",message:{content:[{type:"tool_result",tool_use_id:"s1"}]}}' >> "$d/agent-1.jsonl"
allow   "gate: a subagent commit from before implement does not count" $G "$(stop_event "$main")"

# what is a commit
n=0
is_commit() { n=$((n+1)); case_ "yes$n" "$armed"; git_run "$c" "$1"; blocked "gate: commit: $1" "$(stop_event "$c")"; }
not_commit() { n=$((n+1)); case_ "no$n" "$armed"; git_run "$c" "$1"; allow "gate: not a commit: $1" $G "$(stop_event "$c")"; }
is_commit  'git -C "/a b" -c k=v commit -m x'
is_commit  'cd x && git commit -m "a; b"'
is_commit  $'git add .\ngit commit -m x'
is_commit  $'git add . && \\\ngit commit -m x'
is_commit  'GIT_EDITOR=true rtk git commit'
is_commit  $'# it\'s work in progress\ngit commit -am wip\n# that\'s all'
is_commit  $'ls # don\'t\ngit commit -m x\necho # can\'t'
is_commit  'echo a#b; git commit -m x'
is_commit  $'git log -1 <<<abc\ngit commit -m x\nabc'
is_commit  'sudo -u x git commit -m x'
is_commit  'nice git commit -m x'
is_commit  'timeout 30 git commit -m x'
not_commit 'sudo ls git-commit-notes'
# shlex is quadratic on a huge word: 1 MB took 19 s, past the hook's timeout
case_ huge "$armed"; { printf "echo '"; head -c 3000000 /dev/zero | tr '\0' a; printf "'; git commit -m x"; } > "$T/huge.cmd"
jq -nc --rawfile c "$T/huge.cmd" '{type:"assistant",message:{content:[{type:"tool_use",id:"c1",name:"Bash",input:{command:$c}}]}}' >> "$c"
jq -nc '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"c1"}]}}' >> "$c"
out="$(stop_event "$c" | timeout 10 python3 "$H/$G" 2>&1)"
case "$out" in *'"decision": "block"'*) check "gate: a commit in a huge command is judged within the timeout" 0 "" ;; *) check "gate: a commit in a huge command is judged within the timeout" 1 "$out" ;; esac
# a minified lockfile on one line: many `git`, no commit. A killed hook prints nothing too, so check the exit code
case_ lockfile "$armed"; { printf "echo '"; yes 'git+https://x ' | head -n 20000 | tr -d '\n'; printf "'"; } > "$T/lock.cmd"
jq -nc --rawfile c "$T/lock.cmd" '{type:"assistant",message:{content:[{type:"tool_use",id:"c1",name:"Bash",input:{command:$c}}]}}' >> "$c"
jq -nc '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"c1"}]}}' >> "$c"
out="$(stop_event "$c" | timeout 10 python3 "$H/$G" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && check "gate: a huge command full of git is judged within the timeout" 0 "" || check "gate: a huge command full of git is judged within the timeout" 1 "rc=$rc $out"
not_commit $'# git commit later\nls'
is_commit  'if git commit -m x; then echo ok; fi'
is_commit  'if false; then :; elif git commit -m x; then :; else git status; fi'
is_commit  'while ! git commit -m x; do sleep 1; done'
is_commit  'until git commit -m x; do :; done'
is_commit  'if true; then :; else git commit -m x; fi'
is_commit  'out=$(git commit -m x)'
is_commit  $'git commit -m "it\'s \\"x'
is_commit  $'cat > f <<\'EOF\'\nthe daemon\'s "rules\nEOF\ngit add -A && git commit -q -F - <<\'M\'\nfix: it\'s done\nM'
not_commit $'cat > f <<EOF\ngit commit -m x\nEOF\nls'
not_commit 'grep -rn "git commit" .'
not_commit 'echo "run git commit later"'
not_commit 'git log --grep commit && git commit-tree x'

case_ brief; typed "$c" $'do the work\nREVIEW-GATE: code-review\n'; git_run "$c" 'git commit -m x'
blocked "gate: brief marker arms it"                     "$(stop_event "$c")"
review "$c"
allow   "gate: personal review satisfies a brief"        $G "$(stop_event "$c")"
case_ list; say "$c" '{"type":"user","message":{"content":[{"type":"text","text":"REVIEW-GATE: code-review"}]}}'; git_run "$c" 'git commit -m x'
blocked "gate: brief sent as a list of blocks"           "$(stop_event "$c")"
mkdir -p "$T/lonely"; cp "$H/implement-review-gate.py" "$T/lonely/"
out="$(echo '{}' | python3 -I "$T/lonely/implement-review-gate.py" 2>&1)"
case "$out" in *systemMessage*'gate is off'*) check "gate: a broken import fails open with a warning" 0 "" ;; *) check "gate: a broken import fails open with a warning" 1 "$out" ;; esac
no_deny "gate: fails open without transcript_path" $G '{"hook_event_name":"Stop"}'

case_ builtin "$done_"; skill_call "$c" code-review
blocked "gate: a bare code-review call alone does not count" "$(stop_event "$c")"
case_ project "$done_"; skill_load "$c" /repo/.claude/skills/code-review
blocked "gate: a code-review from another folder does not count" "$(stop_event "$c")"
case_ fake "$done_"; skill_load "$c" "$HOME/.claude/skills/code-review" false
blocked "gate: a typed base-dir line does not count"     "$(stop_event "$c")"
lock $m someone/else
blocked "gate: code-review from another source does not count" "$(stop_event "$ok")"
lock someone/else $m
allow   "gate: implement from another source does not arm it" $G "$(stop_event "$done_")"
lock $m $m
rm "$HOME/.claude/skills/code-review"; mkdir "$HOME/.claude/skills/code-review"
blocked "gate: a folder replacing the installed link does not count" "$(stop_event "$ok")"
rmdir "$HOME/.claude/skills/code-review"; ln -s "$HOME/.agents/skills/code-review" "$HOME/.claude/skills/code-review"
mkdir -p "$T/state/skills"; mv "$HOME/.agents/.skill-lock.json" "$T/state/skills/"
out="$(printf '%s' "$(stop_event "$done_")" | XDG_STATE_HOME="$T/state" run $G)"
case "$out" in *'"decision": "block"'*) check "gate: lock found under XDG_STATE_HOME" 0 "" ;; *) check "gate: lock found under XDG_STATE_HOME" 1 "$out" ;; esac
allow   "gate: no lock, personal implement does not arm" $G "$(stop_event "$done_")"
}

sec_mattpocock_plugin_fallback() {
# --- the mattpocock-skills plugin as a fallback
F=mattpocock-plugin-fallback.py
lock $m $m
P="$HOME/.claude/plugins/cache/mk/mattpocock-skills/1.3.1"
for s in implement code-review wait-what; do mkdir -p "$P/skills/eng/$s"; echo x > "$P/skills/eng/$s/SKILL.md"; done
echo x > "$HOME/.agents/skills/implement/SKILL.md"; echo x > "$HOME/.agents/skills/code-review/SKILL.md"
plugin_installed() { jq -nc --arg p "$P" '{plugins:{"mattpocock-skills@mk":[{installPath:$p}]}}' > "$HOME/.claude/plugins/installed_plugins.json"; }
plugin_installed
mkdir -p "$P/.claude-plugin"; echo '{"skills":["./skills/eng/implement","./skills/eng/code-review","./skills/eng/wait-what/"]}' > "$P/.claude-plugin/plugin.json"
skill_use() { jq -nc --arg s "$1" --arg d "${2:-$T}" '{hook_event_name:"PreToolUse",tool_name:"Skill",cwd:$d,tool_input:{skill:$s}}'; }
typed_cmd() { jq -nc --arg s "$1" '{hook_event_name:"UserPromptExpansion",command_name:$s,command_source:"plugin"}'; }
warns() { # name, event: tells the user and the model, and never decides the permission
  local out; out="$(printf '%s' "$2" | run $F)"
  if printf '%s' "$out" | jq -e '(.systemMessage|test("USING THE PLUGIN")) and (.hookSpecificOutput.additionalContext|test("MUST")) and (.hookSpecificOutput|has("permissionDecision")|not) and (has("decision")|not)' >/dev/null 2>&1; then check "$1" 0 ""; else check "$1" 1 "$out"; fi
}

deny     "fallback: plugin skill refused while the personal one exists" $F "$(skill_use mattpocock-skills:code-review)"
contains "fallback: typed plugin command refused while the personal one exists" $F "$(typed_cmd mattpocock-skills:implement)" '"decision": "block"'
warns    "fallback: plugin skill with no personal one warns"        "$(skill_use mattpocock-skills:wait-what)"
warns    "fallback: typed plugin command with no personal one warns" "$(typed_cmd mattpocock-skills:wait-what)"
allow    "fallback: bare personal skill is left alone"              $F "$(skill_use code-review)"
allow    "fallback: bare name the plugin lacks is left alone"       $F "$(skill_use unslop)"
mkdir -p "$P/skills/wip/draft"; echo x > "$P/skills/wip/draft/SKILL.md"
allow    "fallback: a skill the manifest does not list is left alone" $F "$(skill_use draft)"
contains "fallback: a listed one still goes to the plugin"        $F "$(skill_use wait-what)" 'mattpocock-skills:wait-what'
allow    "fallback: another plugin is left alone"                   $F "$(skill_use ponytail:ponytail)"
allow    "fallback: another typed command is left alone"            $F "$(typed_cmd ponytail:ponytail)"
contains "fallback: bare name with no personal skill goes to the plugin" $F "$(skill_use wait-what)" 'mattpocock-skills:wait-what'
mkdir -p "$T/.claude/skills/wait-what"; echo x > "$T/.claude/skills/wait-what/SKILL.md"
allow    "fallback: a project skill of that name wins"              $F "$(skill_use wait-what)"
rm -r "$T/.claude/skills/wait-what"
mkdir -p "$T/repo/sub/deep"
mkdir -p "$T/repo/.git" "$T/repo/.claude/skills/wait-what"; echo x > "$T/repo/.claude/skills/wait-what/SKILL.md"
allow    "fallback: a project skill in a parent folder wins"       $F "$(skill_use wait-what "$T/repo/sub/deep")"
rm -r "$T/repo/.claude/skills/wait-what"
mkdir -p "$T/.claude/skills/wait-what"; echo x > "$T/.claude/skills/wait-what/SKILL.md"
contains "fallback: a skill above the repository root is not loaded" $F "$(skill_use wait-what "$T/repo/sub")" 'mattpocock-skills:wait-what'
rm -r "$T/.claude/skills/wait-what"
mkdir -p "$T/repo/.claude/commands"; echo x > "$T/repo/.claude/commands/wait-what.md"
allow    "fallback: a project command of that name wins"           $F "$(skill_use wait-what "$T/repo/sub")"
rm "$T/repo/.claude/commands/wait-what.md"
mkdir -p "$HOME/.claude/commands"; echo x > "$HOME/.claude/commands/wait-what.md"
allow    "fallback: a personal command of that name wins"          $F "$(skill_use wait-what "$T/repo/sub")"
rm "$HOME/.claude/commands/wait-what.md"
contains "fallback: the redirect covers user-only skills"          $F "$(skill_use wait-what)" 'type /mattpocock-skills:wait-what'
mkdir -p "$HOME/.claude/skills/wait-what"; echo x > "$HOME/.claude/skills/wait-what/SKILL.md"
contains "fallback: a copy not from mattpocock/skills is named as such" $F "$(skill_use mattpocock-skills:wait-what)" 'your local `wait-what` did not come from mattpocock/skills'
rm -r "$HOME/.claude/skills/wait-what"
out="$(printf '%s' "$(skill_use mattpocock-skills:wait-what)" | run $F)"
case "$out" in *'your local'*) check "fallback: no local copy, no mention of one" 1 "$out" ;; *) check "fallback: no local copy, no mention of one" 0 "" ;; esac
scoped() { jq -nc --arg p "$P" --arg s "$1" --arg d "$2" '{plugins:{"mattpocock-skills@mk":[{installPath:$p,scope:$s,projectPath:$d}]}}' > "$HOME/.claude/plugins/installed_plugins.json"; }
scoped project "$T/repo"
contains "fallback: a project install counts inside its project"   $F "$(skill_use wait-what "$T/repo/sub")" 'mattpocock-skills:wait-what'
allow    "fallback: a project install does not count elsewhere"    $F "$(skill_use wait-what "$T/repo-other")"
scoped local "$T/repo"
allow    "fallback: nor does a local one"                          $F "$(skill_use wait-what "$T")"
scoped user ""
contains "fallback: a user install counts everywhere"              $F "$(skill_use wait-what)" 'mattpocock-skills:wait-what'
plugin_installed
echo '{"enabledPlugins":{"mattpocock-skills@mk":false}}' > "$HOME/.claude/settings.json"
allow    "fallback: a disabled plugin gets no redirect"             $F "$(skill_use wait-what)"
rm "$HOME/.claude/settings.json"
contains "fallback: a crash still tells the user"                   $F 'not json' 'could not check'

G=implement-review-gate.py
# the gate with the plugin
plug() { skill_load "$1" "$P/skills/eng/$2"; }
case_ pimpl; plug "$c" implement; git_run "$c" 'git commit -m x'; pimpl="$c"
blocked "gate: plugin implement arms it"                           "$(stop_event "$c")"
contains "gate: points to the personal review when it exists"      $G "$(stop_event "$c")" 'the personal one from mattpocock/skills'
case_ prev "$pimpl"; plug "$c" code-review; prev="$c"
blocked "gate: plugin review does not count while the personal one exists" "$(stop_event "$c")"
lock $m someone/else
allow    "gate: plugin review counts without the personal one"     $G "$(stop_event "$prev")"
contains "gate: points to the plugin review, announced"            $G "$(stop_event "$pimpl")" 'mattpocock-skills:code-review` (plugin fallback'
case_ pbrief; typed "$c" 'REVIEW-GATE: code-review'; git_run "$c" 'git commit -m x'; plug "$c" code-review; pbrief="$c"
allow    "gate: plugin review satisfies a brief"                   $G "$(stop_event "$pbrief")"
rm "$HOME/.claude/plugins/installed_plugins.json"
blocked "gate: a plugin folder that is not installed does not count" "$(stop_event "$pbrief")"
allow   "gate: nor does it arm"                                    $G "$(stop_event "$prev")"
plugin_installed; lock $m $m
scoped project "$T/repo"
in_dir() { stop_event "$1" | jq -c --arg d "$2" '. + {cwd:$d}'; }
blocked "gate: a project install of the plugin counts in its project" "$(in_dir "$pimpl" "$T/repo/sub")"
allow   "gate: and not outside it"                                 $G "$(in_dir "$pimpl" "$T")"
plugin_installed
case_ oldmark; typed "$c" $'x\nREVIEW-GATE: mattpocock-skills:code-review\n'; git_run "$c" 'git commit -m x'
blocked "gate: the old brief marker still arms it"                 "$(stop_event "$c")"

}

sec_advisor_leak_audit() {
# --- advisor-leak-audit
G=advisor-leak-audit.py
printf '%s\n' '{"type":"user","message":{"content":"hello"}}' > "$T/none.jsonl"
none="$T/none.jsonl"
sub="$T/sub.jsonl"
printf '%s\n' '{"content":[{"type":"advisor_tool_result"}]}' > "$sub"
event="$(jq -nc --arg p "$sub" '{agent_transcript_path:$p,agent_type:"Explore",agent_id:"a1"}')"
contains "advisor-audit: warns on a call"     $G "$event" 'Advisor leak'
grep -q 'calls=1' "$HOME/.claude/advisor-leaks.log" && check "advisor-audit: writes the log" 0 "" || check "advisor-audit: writes the log" 1 ""
allow    "advisor-audit: no call, no output"  $G "$(jq -nc --arg p "$none" '{agent_transcript_path:$p}')"
allow    "advisor-audit: ignores empty stdin" $G ''
allow    "advisor-audit: ignores a null event" $G 'null'
yes 'x calls=1' | head -n 120000 > "$HOME/.claude/advisor-leaks.log" # about 1.2 MB
printf '%s' "$event" | python3 "$H/$G" > /dev/null
log_lines="$(wc -l < "$HOME/.claude/advisor-leaks.log")"
[ "$log_lines" -le 1001 ] && check "advisor-audit: trims a big log" 0 "" || check "advisor-audit: trims a big log" 1 "$log_lines lines"

}

sec_skills_lint() {
# --- skills lint: the checks that would have caught the router and rename bugs
SK="$(cd "$H/../skills" && pwd)"

bad=""
for d in "$SK"/*/; do
  n="$(basename "$d")"
  name="$(sed -n 's/^name:[[:space:]]*"\{0,1\}\([^"]*[^"[:space:]]\)"\{0,1\}[[:space:]]*$/\1/p' "$d/SKILL.md" | head -n 1)"
  [ "$name" = "$n" ] || bad="$bad $n(name=$name)"
done
[ -z "$bad" ] && check "skills: frontmatter name matches the folder" 0 "" || check "skills: frontmatter name matches the folder" 1 "$bad"

bad=""
while IFS= read -r hit; do
  f="${hit%%:*}"; target="${hit#*](}"; target="${target%)}"
  [ -f "$(dirname "$f")/$target" ] || bad="$bad ${f#"$SK"/}->$target"
done < <(grep -rHEo '\]\(\.\./[a-z0-9-]+/SKILL\.md\)' "$SK" --include='*.md')
[ -z "$bad" ] && check "skills: no broken ../x/SKILL.md links" 0 "" || check "skills: no broken ../x/SKILL.md links" 1 "$bad"

stale="$(grep -rlE 'pr-flow|prosa-ptbr' "$SK" 2>/dev/null | tr '\n' ' ')"
[ -z "$stale" ] && check "skills: no stale pr-flow or prosa-ptbr names" 0 "" || check "skills: no stale pr-flow or prosa-ptbr names" 1 "$stale"

bad=""
for p in $(grep -E '^(\||Always on)' "$SK/principles/SKILL.md" | grep -oE '`principle-[a-z0-9-]+`' | tr -d '`' | sort -u); do
  [ -f "$SK/$p/SKILL.md" ] || { bad="$bad $p(missing)"; continue; }
  awk 'NR > 1 && /^---$/ { exit } /^disable-model-invocation:[[:space:]]*true/ { f = 1 } END { exit !f }' "$SK/$p/SKILL.md" && bad="$bad $p(user-only)"
done
[ -z "$bad" ] && check "skills: the router points only at skills the model can load" 0 "" || check "skills: the router points only at skills the model can load" 1 "$bad"

}

# --- runner-cli: the argument contract of this script (bad input must fail, not run nothing)
sec_runner_cli() {
  local self="${BASH_SOURCE[0]}" rc
  for bad in nope '' -gate; do
    bash "$self" "$bad" > /dev/null 2>&1; rc=$?
    [ "$rc" -eq 2 ] && check "runner-cli: '$bad' exits 2" 0 "" || check "runner-cli: '$bad' exits 2" 1 "rc=$rc"
  done
  out="$(bash "$self" --list 2>&1)"; rc=$?
  { [ "$rc" -eq 0 ] && [[ "$out" == *grill-ui* ]] && [[ "$out" == *alias* ]]; } && check "runner-cli: --list exits 0 and names the targets" 0 "" || check "runner-cli: --list exits 0 and names the targets" 1 "rc=$rc $out"
}

sec_grill_ui() {
# --- grill-ui: server and markdown tests (needs node 20+)
if out="$(node --test "$H"/../tests/grill-ui/*.test.mjs 2>&1)"; then check "grill-ui: node tests" 0 ""; else printf '%s\n' "$out" | tail -n 80; check "grill-ui: node tests" 1 "see output above"; fi

}

ran=()
for s in "${SECTIONS[@]}"; do
  if [ "${#filters[@]}" -eq 0 ] || [[ "$want" == *" $s "* ]]; then
    ran+=("$s")
    "sec_${s//-/_}"
  fi
done

if [ "${#filters[@]}" -eq 0 ]; then
  printf '%d passed, %d failed\n' "$pass" "$fail"
else
  printf 'FILTERED (%s): %d passed, %d failed — not a full run\n' "$(IFS=,; echo "${ran[*]}")" "$pass" "$fail"
fi
[ "$fail" -eq 0 ]
