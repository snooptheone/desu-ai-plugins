#!/usr/bin/env python3
"""Stop: after /implement, don't let the turn end on a commit that no code-review covered.

The implement skill lists "call code-review" as a plain line; agents skipped it. This turns that line
into a gate. It checks that the review happened, not its order against the commit: mattpocock's skill
has had both orders.
Works with mattpocock's `implement` and `code-review`, added as personal skills with `npx skills`.
Each commit is judged by the first Stop after it. Subagent commits and reviews count too.
Fails open: a gate that blocks on its own crash would stop every session, armed or not.
"""
import glob, json, os, re, shlex, sys

# A brief for a child session (not started with /implement) arms the gate with this line on its own.
BRIEF_MARKER = re.compile(r"^REVIEW-GATE: code-review\s*$", re.M)
# A heredoc body is data, and its stray quotes would swallow the commands after it. Group 1 is the line that opens it.
HEREDOC = re.compile(r"(<<-?[ \t]*(['\"]?)(\w+)\2[^\n]*)\n.*?^[ \t]*\3[ \t]*$", re.S | re.M)
# Start of the block reason; also how a Stop record that this gate blocked is recognised.
BLOCKED = "The implement skill requires a code review"


def briefed(entry):
    """True if a user message carries the gate marker line."""
    msg = entry.get("message") or {}
    content = msg.get("content")
    if entry.get("type") != "user":
        return False
    if isinstance(content, str):
        return bool(BRIEF_MARKER.search(content))
    return any(
        isinstance(b, dict) and b.get("type") == "text" and BRIEF_MARKER.search(b.get("text", ""))
        for b in content or []
    )

def skills_dir():
    return os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "skills")

def loaded(entry):
    """Name of the personal skill whose text this entry loaded, else None.

    Claude Code logs a skill load as a meta user entry naming the folder. The built-in skills never
    come from the personal skills folder. The format is internal: if it changes, personal skills stop counting.
    """
    if entry.get("type") != "user" or entry.get("isMeta") is not True:
        return None
    content = (entry.get("message") or {}).get("content")
    if not isinstance(content, str):
        content = "".join(b.get("text", "") for b in content or [] if isinstance(b, dict))
    prefix = "Base directory for this skill: "
    first = content.split("\n", 1)[0]
    folder = first[len(prefix):]
    if not first.startswith(prefix) or os.path.dirname(folder) != skills_dir():
        return None
    return os.path.basename(folder)

def from_matt(name):
    """True if the personal skill `name` is the one `npx skills` installed from mattpocock/skills.

    shortcut: trusts the lock's source, a hand-edited SKILL.md still counts; compare skillFolderHash if that bites.
    """
    home = os.path.expanduser("~")
    state = os.environ.get("XDG_STATE_HOME")
    lock = os.path.join(state, "skills") if state else os.path.join(home, ".agents")
    try:
        with open(os.path.join(lock, ".skill-lock.json")) as f:
            source = json.load(f)["skills"][name]["source"]
    except (OSError, ValueError, KeyError, TypeError):
        return False
    installed = os.path.join(home, ".agents", "skills", name)
    return source == "mattpocock/skills" and os.path.realpath(os.path.join(skills_dir(), name)) == os.path.realpath(installed)


def blocks(entry, kind):
    content = (entry.get("message") or {}).get("content")
    return [b for b in content if isinstance(b, dict) and b.get("type") == kind] if isinstance(content, list) else []


def is_commit(command):
    """True if the shell command runs `git commit`; a quoted mention such as `grep "git commit"` does not.

    shortcut: `timeout 30 git commit`, `bash -c "git commit"` and `git merge` are not seen, and
    `git commit --dry-run` counts; parse those if agents start committing that way.
    """
    command = HEREDOC.sub(r"\1", command)
    lex = shlex.shlex(command.replace("\\\n", " "), posix=True, punctuation_chars="();<>|&\n")
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, ""
    try:
        words = list(lex)
    except ValueError:  # quoting shlex cannot follow: judge by the text, erring towards a commit
        return re.search(r"\bgit\b[^;&|\n]*\bcommit(?![\w-])", command) is not None
    segment = []
    for word in words + [";"]:
        if word.strip("();<>|&\n"):
            segment.append(word)
            continue
        while segment and (re.match(r"\w+=", segment[0]) or segment[0] in ("rtk", "env", "command", "time", "if", "elif", "while", "until", "then", "else", "do", "{", "!")):
            segment.pop(0)
        if segment and os.path.basename(segment[0]) == "git":
            args = segment[1:]
            while args and args[0].startswith("-"):
                args = args[2 if args[0] in ("-C", "-c", "--git-dir", "--work-tree") else 1:]
            if args[:1] == ["commit"]:
                return True
        segment = []
    return False


def read(path, subagent):
    with open(path, errors="ignore") as f:
        for line in f:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if isinstance(entry, dict):
                yield subagent, entry


def history(path):
    """Entries of the session and of its subagents, oldest first."""
    entries = list(read(path, False))
    for sub in sorted(glob.glob(os.path.join(glob.escape(os.path.splitext(path)[0]), "subagents", "**", "*.jsonl"), recursive=True)):
        entries += read(sub, True)
    timed, last = [], ""
    for subagent, entry in entries:
        last = entry.get("timestamp") or last  # an entry without a time stays after its neighbour
        timed.append((last, subagent, entry))
    return sorted(timed, key=lambda t: t[0])


def judged(entry):
    """True for the record of a Stop that this gate did not block: commits before it were already judged."""
    return entry.get("subtype") == "stop_hook_summary" and BLOCKED not in json.dumps(entry.get("hookErrors"))


try:
    d = json.load(sys.stdin)
    implemented = reviewed = committed = False
    pending = set()  # ids of `git commit` calls still waiting for their result
    for _, subagent, entry in history(d["transcript_path"]):
        if not subagent and judged(entry):
            if committed:
                reviewed = False  # that review covered that commit; later work needs its own
            committed = False
        skill = loaded(entry)
        if skill and not from_matt(skill):
            skill = None
        if not subagent and briefed(entry):
            implemented = True  # keeps `reviewed`: a review run earlier still counts
        if not subagent and skill == "implement":
            implemented, reviewed = True, False  # a new /implement restarts the requirement
        if implemented and skill == "code-review":
            reviewed = True
        for b in blocks(entry, "tool_use"):
            if b.get("name") == "Bash" and is_commit((b.get("input") or {}).get("command", "")):
                pending.add(b.get("id"))
        for b in blocks(entry, "tool_result"):
            if b.get("tool_use_id") in pending:
                pending.discard(b.get("tool_use_id"))
                committed = committed or (implemented and not b.get("is_error"))
    if committed and not reviewed:
        why = (
            f"{BLOCKED}, and this session committed without one. Call the Skill `code-review` (the one "
            "from mattpocock/skills) on the work since the starting point, report the findings and commit "
            "any fixes. If it is not installed (`npx skills add mattpocock/skills`) or the review is "
            "impossible, tell the user why. Do not skip it silently."
        )
        if d.get("stop_hook_active"):  # already continued once: blocking again could loop forever
            print(json.dumps({"systemMessage": "implement-review-gate: the turn ended with a commit that no code-review covered."}))
        else:
            print(json.dumps({"decision": "block", "reason": why}))
except Exception as e:
    print(json.dumps({"systemMessage": f"implement-review-gate.py failed ({e!r}); the review gate is off for this turn."}))
