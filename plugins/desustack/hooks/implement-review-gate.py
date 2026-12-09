#!/usr/bin/env python3
"""Stop: after /implement, don't let the turn end on a commit that no code-review covered.

The implement skill lists "call code-review" as a plain line; agents skipped it. This turns that line
into a gate. It checks that the review happened, not its order against the commit: mattpocock's skill
has had both orders.
Works with mattpocock's `implement` and `code-review`, added as personal skills with `npx skills`. The
`mattpocock-skills` plugin's copies stand in only where the personal one is absent.
Each commit is judged by the first Stop after it. Subagent commits and reviews count too.
After a review, a commit that cannot change behavior (only tests, docs, Markdown, or comments and docstrings
in .py, .mjs and .sh files) needs no new review: otherwise a review's own fixes would start a loop.
Anything the hook cannot classify counts as code. A git error counts as exempt (fail open).
Fails open: a gate that blocks on its own crash would stop every session, armed or not.
"""
import ast, glob, json, os, re, shlex, subprocess, sys

try:
    from mattpocock import PLUGIN, from_matt, plugin_paths, skills_dir
except Exception as e:
    print(json.dumps({"systemMessage": f"implement-review-gate.py failed ({e!r}); the review gate is off for this turn."}))
    sys.exit(0)

# A brief for a child session (not started with /implement) arms the gate with this line on its own.
BRIEF_MARKER = re.compile(r"^REVIEW-GATE: (?:mattpocock-skills:)?code-review\s*$", re.M)
# A heredoc body is data, and its stray quotes would swallow the commands after it. Group 1 is the line that opens it.
HEREDOC = re.compile(r"((?<!<)<<(?!<)-?[ \t]*(['\"]?)(\w+)\2[^\n]*)\n.*?^[ \t]*\3[ \t]*$", re.S | re.M)
RUNNERS = ("sudo", "nice", "nohup", "timeout")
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

def loaded(entry):
    """(name, folder) of the skill whose text this entry loaded, else None.

    Claude Code logs a skill load as a meta user entry naming the folder. The built-in skills never
    come from a skills folder. The format is internal: if it changes, skills stop counting.
    """
    if entry.get("type") != "user" or entry.get("isMeta") is not True:
        return None
    content = (entry.get("message") or {}).get("content")
    if not isinstance(content, str):
        content = "".join(b.get("text", "") for b in content or [] if isinstance(b, dict))
    prefix = "Base directory for this skill: "
    first = content.split("\n", 1)[0]
    if not first.startswith(prefix):
        return None
    folder = first[len(prefix):]
    return os.path.basename(folder), folder


def counted(entry, plugin):
    """Name of the mattpocock skill this entry loaded: the personal one, or the plugin's copy."""
    found = loaded(entry)
    if not found:
        return None
    name, folder = found
    if os.path.dirname(folder) == skills_dir():
        return name if from_matt(name) else None
    if any(folder.startswith(os.path.join(root, "skills", "")) for root in plugin):
        # an implement run needs its review whichever copy ran; a review counts only as a fallback
        return name if name == "implement" or not from_matt(name) else None
    return None


def how_to_review(plugin):
    if from_matt("code-review"):
        return "Call the Skill `code-review` (the personal one from mattpocock/skills)"
    if plugin:
        return (f"Call the Skill `{PLUGIN}:code-review` (plugin fallback, the personal one is absent) and tell the "
                "user you are using the plugin")
    return "Install mattpocock's `code-review` (`npx skills add mattpocock/skills`) and call it"


def blocks(entry, kind):
    content = (entry.get("message") or {}).get("content")
    return [b for b in content if isinstance(b, dict) and b.get("type") == kind] if isinstance(content, list) else []


def is_commit(command):
    """True if the shell command runs `git commit`; a quoted mention such as `grep "git commit"` does not.

    shortcut: `bash -c "git commit"` and `git merge` are not seen, and
    `git commit --dry-run` counts; parse those if agents start committing that way.
    """
    if len(command) > 200_000:  # shlex and HEREDOC are quadratic on huge input (bash-guard has the same limit)
        return _mentions_commit(command)
    # shortcut: HEREDOC is quadratic in unterminated `<<word` marks, which takes thousands of them to matter
    command = HEREDOC.sub(r"\1", command).replace("\\\n", " ")
    # two readings, either one counts: without comments a stray apostrophe in `# it's` hides the next line;
    # with them shlex also cuts at a mid-word `#`, as in `echo a#b; git commit`
    return _reads_commit(command, "") or _reads_commit(command.replace("\n", "\n;"), "#")


def _mentions_commit(command):
    """Judge by the text alone, erring towards a commit: `git`, then `commit` before the next separator.
    One pass per segment, since a single regex backtracks over every `git` of a long line.
    """
    for segment in re.split(r"[;&|\n]+", command):
        git = re.search(r"\bgit\b", segment)
        if git and re.compile(r"\bcommit(?![\w-])").search(segment, git.end()):
            return True
    return False


def _reads_commit(command, commenters):
    lex = shlex.shlex(command, posix=True, punctuation_chars="();<>|&\n")
    lex.whitespace, lex.whitespace_split, lex.commenters = " \t\r", True, commenters
    try:
        words = list(lex)
    except ValueError:  # quoting shlex cannot follow
        return _mentions_commit(command)
    segment = []
    for word in words + [";"]:
        if word.strip("();<>|&\n"):
            segment.append(word)
            continue
        while segment and (re.match(r"\w+=", segment[0]) or segment[0] in ("rtk", "env", "command", "time", "if", "elif", "while", "until", "then", "else", "do", "{", "!")):
            segment.pop(0)
        if segment and os.path.basename(segment[0]) in RUNNERS:  # their options vary: skip to the first `git`
            while segment and os.path.basename(segment[0]) != "git":
                segment.pop(0)
        if segment and os.path.basename(segment[0]) == "git":
            args = segment[1:]
            while args and args[0].startswith("-"):
                args = args[2 if args[0] in ("-C", "-c", "--git-dir", "--work-tree") else 1:]
            if args[:1] == ["commit"]:
                return True
        segment = []
    return False


def sha_of(result):
    """Abbreviated hash from `git commit` output (`[main abc1234] msg`) or `rtk git commit` output
    (`ok abc1234`), else None. `rtk git commit -q` prints a bare `ok`: genuinely hashless."""
    content = result.get("content")
    if not isinstance(content, str):
        content = "".join(b.get("text", "") for b in content or [] if isinstance(b, dict))
    m = re.search(r"^\[[^\]\n]* ([0-9a-f]{7,40})\]|^ok ([0-9a-f]{7,40})\b", content, re.M)
    return m and (m.group(1) or m.group(2))


def git(cwd, *args):
    return subprocess.run(["git", "-C", cwd, *args], capture_output=True, timeout=10, check=True).stdout.decode(errors="replace")


def py_ast(text):
    """AST dump without docstrings: comments, blanks and formatting never reach an AST."""
    tree = ast.parse(text)
    for node in ast.walk(tree):
        body = getattr(node, "body", None)
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and body \
                and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant) \
                and isinstance(body[0].value.value, str):
            node.body = body[1:] or [ast.Pass()]
    return ast.dump(tree)


def _sh_quote(line, quote):
    """Return the quote (' or \") still open at the end of a shell line, else None."""
    i = 0
    while i < len(line):
        c = line[i]
        if quote is None:
            if c == "\\":
                i += 1
            elif c == "#" and (i == 0 or line[i - 1] in " \t;(&|"):
                break
            elif c in ("'", '"'):
                quote = c
        elif quote == "'":
            if c == "'":
                quote = None
        elif c == "\\":
            i += 1
        elif c == '"':
            quote = None
        i += 1
    return quote


def code_lines(text, ext):
    """Lines of a .mjs or .sh file without whole-line comments and blanks.

    shortcut: a trailing comment, code sharing a line with a `/* */` and an escaped backtick count as code.
    """
    out, block, inside = [], False, None  # inside: open template literal (mjs), heredoc delimiter or quote (sh)
    for line in text.splitlines():
        line, stripped = line.rstrip(), line.strip()
        if inside is not None:
            out.append(line)
            if ext == ".sh":
                if inside in ("'", '"'):
                    inside = _sh_quote(line, inside)
                elif stripped == inside:
                    inside = None
            if ext == ".mjs" and line.count("`") % 2:
                inside = None
            continue
        if not stripped:
            continue
        if ext == ".sh" and stripped.startswith("#") and not stripped.startswith("#!"):
            continue
        if ext == ".mjs":
            closes = stripped.find("*/")
            only_end = closes != -1 and closes == len(stripped) - 2
            if block:
                block = closes == -1
                if block or only_end:
                    continue
            elif stripped.startswith("//"):
                continue
            elif stripped.startswith("/*") and (closes == -1 or only_end):
                block = closes == -1
                continue
            if line.count("`") % 2:
                inside = True
        if ext == ".sh":
            quote = _sh_quote(line, None)
            if quote is not None:
                inside = quote
            elif m := re.search(r"<<-?\s*['\"]?(\w+)", line):
                inside = m.group(1)
        out.append(line)
    return out


def same_behavior(old, new, ext):
    if ext == ".py":
        shebang = lambda text: text.split("\n", 1)[0] if text.startswith("#!") else ""  # the interpreter is behavior
        return shebang(old) == shebang(new) and py_ast(old) == py_ast(new)
    return code_lines(old, ext) == code_lines(new, ext)


def exempt_commit(cwd, sha):
    """True if the commit cannot change behavior. What the hook cannot classify counts as code; a git failure fails open."""
    if not sha:
        return False
    try:
        fields = git(cwd, "diff-tree", "--root", "--no-commit-id", "-r", "--no-renames", "--raw", "-z", sha).split("\0")[:-1]
        if not fields:  # a merge or an empty commit
            return False
        for meta, path in zip(fields[::2], fields[1::2]):  # meta: ":100644 100644 <sha> <sha> M"
            old_mode, new_mode, *_, status = meta[1:].split()
            if path.endswith(".md") or {"tests", "docs"} & set(path.split("/")[:-1]):
                continue
            ext = os.path.splitext(path)[1]
            if status != "M" or old_mode != new_mode or ext not in (".py", ".mjs", ".sh"):
                return False
            try:
                if not same_behavior(git(cwd, "show", f"{sha}^:{path}"), git(cwd, "show", f"{sha}:{path}"), ext):
                    return False
            except (SyntaxError, ValueError, RecursionError):
                return False
        return True
    except (subprocess.SubprocessError, OSError):
        return True  # fail open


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
    cwd = d.get("cwd") or "."
    plugin = plugin_paths(cwd)
    implemented = reviewed = committed = covered = hashless_head = False  # covered: a review is newer than every unreviewed code commit
    pending = set()  # ids of `git commit` calls still waiting for their result
    for _, subagent, entry in history(d["transcript_path"]):
        if not subagent and entry.get("subtype") == "stop_hook_summary":
            if judged(entry):
                if committed or hashless_head:
                    reviewed = False  # that review covered that commit; later work needs its own
                committed = hashless_head = False  # a hashless commit was classified by HEAD at that Stop
            elif hashless_head:  # this Stop blocked on that hashless commit, so it was code
                committed, covered, hashless_head = True, False, False
        skill = counted(entry, plugin)
        if not subagent and briefed(entry):
            implemented = True  # keeps `reviewed`: a review run earlier still counts
        if not subagent and skill == "implement":
            implemented, reviewed, covered = True, False, False  # a new /implement restarts the requirement
        if implemented and skill == "code-review":
            reviewed = covered = True
        for b in blocks(entry, "tool_use"):
            if b.get("name") == "Bash" and is_commit((b.get("input") or {}).get("command", "")):
                pending.add(b.get("id"))
        for b in blocks(entry, "tool_result"):
            if b.get("tool_use_id") in pending:
                pending.discard(b.get("tool_use_id"))
                if not implemented or b.get("is_error"):
                    continue
                if hashless_head:  # an earlier commit had no hash and is not HEAD any more: code
                    committed, covered, hashless_head = True, covered and reviewed, False
                sha = sha_of(b)
                if covered and not sha and not subagent:  # `rtk` drops the hash: judge the newest session commit by HEAD at the end; HEAD says nothing of a subagent worktree
                    hashless_head = True
                elif not (covered and exempt_commit(cwd, sha)):
                    committed = True
                    covered = covered and reviewed
    if hashless_head and not exempt_commit(cwd, "HEAD"):
        committed = True
    if committed and not reviewed:
        why = (
            f"{BLOCKED}, and this session committed without one. {how_to_review(plugin)} on the work "
            "since the starting point, report the findings and commit any fixes. If the review is "
            "impossible, tell the user why. Do not skip it silently."
        )
        if d.get("stop_hook_active"):  # already continued once: blocking again could loop forever
            print(json.dumps({"systemMessage": "implement-review-gate: the turn ended with a commit that no code-review covered."}))
        else:
            print(json.dumps({"decision": "block", "reason": why}))
except Exception as e:
    print(json.dumps({"systemMessage": f"implement-review-gate.py failed ({e!r}); the review gate is off for this turn."}))
