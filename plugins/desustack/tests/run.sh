#!/usr/bin/env bash
# Hook evals for the desustack plugin. Needs bash, python3 and jq. No network, no Claude Code.
# Each hook gets a JSON event on stdin; we check what it prints. HOME points at a temp dir.
set -u

H="$(cd "$(dirname "${BASH_SOURCE[0]}")/../hooks" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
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

# --- bash-guard
G=bash-guard.py
deny  "bash-guard: cd down"                   $G "$(bash_event 'cd /usr && ls')"
allow "bash-guard: cd to an ancestor"         $G "$(bash_event 'cd /tmp' /tmp/a/b)"
allow "bash-guard: cd in a subshell"          $G "$(bash_event '( cd /usr && ls )')"
deny  "bash-guard: find /"                    $G "$(bash_event 'find / -name x')"
allow "bash-guard: find / with maxdepth"      $G "$(bash_event 'find / -maxdepth 1')"
deny  "bash-guard: pkill -f without bracket"  $G "$(bash_event 'pkill -f node')"
allow "bash-guard: pkill -f with bracket"     $G "$(bash_event "pkill -f '[n]ode'")"
deny  "bash-guard: --root /"                  $G "$(bash_event 'npx vitest run --root /')"
allow "bash-guard: quoted text is ignored"    $G "$(bash_event 'git commit -m "no cd /usr here"')"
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

# --- implement-review-gate
G=implement-review-gate.py
say() { printf '%s\n' "$2" >> "$1"; } # transcript line
typed() { jq -nc --arg c "$2" '{type:"user",message:{content:$c}}' >> "$1"; }
skill_call() { jq -nc --arg s "$2" '{type:"assistant",message:{content:[{type:"tool_use",name:"Skill",input:{skill:$s}}]}}' >> "$1"; }
stopped() { jq -nc --arg e "${2:-}" '{type:"system",subtype:"stop_hook_summary",hookErrors:(if $e=="" then [] else [$e] end)}' >> "$1"; }
implement() { skill_load "$1" "$HOME/.claude/skills/implement"; }
review() { skill_load "$1" "$HOME/.claude/skills/code-review"; }
git_run() { # file command [is_error]
  jq -nc --arg c "$2" '{type:"assistant",message:{content:[{type:"tool_use",id:"c1",name:"Bash",input:{command:$c}}]}}' >> "$1"
  jq -nc --argjson e "${3:-false}" '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"c1",is_error:$e}]}}' >> "$1"
}
skill_load() { # file folder [isMeta]
  jq -nc --arg c "Base directory for this skill: $2"$'\n\nbody' --argjson m "${3:-true}" \
    '{type:"user",isMeta:$m,message:{content:[{type:"text",text:$c}]}}' >> "$1"
}
stop_event() { jq -nc --arg t "$1" --argjson a "${2:-false}" '{hook_event_name:"Stop",transcript_path:$t,stop_hook_active:$a}'; }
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

case_ armed; armed="$c"; implement "$c"
allow   "gate: implement without a commit may stop"      $G "$(stop_event "$c")"
case_ done "$armed"; git_run "$c" 'git commit -m x'; done_="$c"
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
case_ ticket2 "$ok"; stopped "$c"; git_run "$c" 'git commit -m y'
blocked "gate: a review covers one judged commit, not the whole session" "$(stop_event "$c")"
case_ later "$armed"; review "$c"; stopped "$c"; git_run "$c" 'git commit -m x'
allow   "gate: a review with no commit yet carries to the next turn" $G "$(stop_event "$c")"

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

case_ brief; typed "$c" $'do the work\nREVIEW-GATE: code-review\n'; git_run "$c" 'git commit -m x'; brief="$c"
blocked "gate: brief marker arms it"                     "$(stop_event "$c")"
review "$c"
allow   "gate: personal review satisfies a brief"        $G "$(stop_event "$c")"
case_ list; say "$c" '{"type":"user","message":{"content":[{"type":"text","text":"REVIEW-GATE: code-review"}]}}'; git_run "$c" 'git commit -m x'
blocked "gate: brief sent as a list of blocks"           "$(stop_event "$c")"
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
printf '%s\n' '{"type":"user","message":{"content":"hello"}}' > "$T/none.jsonl"
none="$T/none.jsonl"

# --- advisor-leak-audit
G=advisor-leak-audit.py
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
lines="$(wc -l < "$HOME/.claude/advisor-leaks.log")"
[ "$lines" -le 1001 ] && check "advisor-audit: trims a big log" 0 "" || check "advisor-audit: trims a big log" 1 "$lines lines"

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

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
