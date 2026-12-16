# desustack

Engineering skills, guardrail hooks and one read-only agent for Claude Code.

## Skills

**Pull requests** (from [t3dotgg/tstack](https://github.com/t3dotgg/tstack))

| Skill | Use it to |
|---|---|
| `modernize` | Rebase an old PR and decide whether it should still exist (`MODERNIZE`, `REWORK` or `CLOSE`). |
| `takeover` | Finish someone else's PR, branch or agent thread and keep their credit. |
| `leaving-pr-comments` | Mark comments an agent posts on your behalf with a "responding on behalf of" note. |

None of them pushes, posts or merges on its own. Each outward step needs your request in that turn.

**Engineering** (from [pstack](https://github.com/cursor/plugins/tree/main/pstack))

| Skill | Use it to |
|---|---|
| `unslop` | Cut signs of AI-written text from technical docs. |
| `blast-radius` | Find what a change could break somewhere else before it ships. |
| `correct` | Find the mistakes agents keep repeating in a repo and make each one impossible. |
| `create-verification-skill` | Generate a project-local skill that drives the app the way a user does. |
| `figure-it-out` | Design an auditable playbook when no narrower skill fits. |
| `in-your-own-words` | Restate the user's goals and problem before acting. |
| `show-me-your-work` | Keep a reviewable decision log for long or unattended work. |
| `typescript-best-practices` | Apply TypeScript conventions when reading or editing `.ts` and `.tsx`. |
| `principle-attack-the-premise`, `principle-boundary-discipline`, `principle-build-the-lever`, `principle-encode-lessons-in-structure`, `principle-fix-root-causes`, `principle-foundational-thinking`, `principle-laziness-protocol`, `principle-make-operations-idempotent`, `principle-never-block-on-the-human`, `principle-prove-it-works`, `principle-redesign-from-first-principles`, `principle-sequence-verifiable-units`, `principle-type-system-discipline` | One principle each. |

`principles` is original to this repo: a router that tells Claude which principle skill to read for the situation at hand.

**Interview** (page and server from [jasonku09/grill-with-ui](https://github.com/jasonku09/grill-with-ui))

| Skill | Use it to |
|---|---|
| `grill-ui` | Run mattpocock's grilling on a local browser page. Each question is a card with its own thread. Answer in any order, then press Send. |

`grill-ui` takes its method from the `grilling` and `domain-modeling` skills of [mattpocock/skills](https://github.com/mattpocock/skills), installed with `npx skills` or as the `mattpocock-skills` plugin. "Finish and draft spec" has the agent read the personal `to-spec` skill, draft the spec in the chat, and publish only after you approve it there. "Finish and draft tickets" does the same with `to-tickets`, without a spec. Sessions are stored in `~/.grill-ui` (`GRILL_HOME` overrides it). Using the page from a second machine is untested.

## Hooks

All hooks are Python 3 scripts with no dependencies. Enabling the plugin enables all of them.

| Hook | Event | Effect |
|---|---|---|
| `quiet-output` | PreToolUse (Bash) | Wraps noisy build, test and install commands so only errors, warnings and the summary come back. Rewrites the command. |
| `implement-review-gate` | Stop | After mattpocock's `implement` (or a `REVIEW-GATE: code-review` line in a brief), blocks the turn once if it ends on a commit, from the session or a subagent, that its `code-review` never covered. Review before or after the commit both count. After a review, a commit that only touches tests, docs, Markdown, or comments and docstrings in `.py`, `.mjs` and `.sh` files needs no new review; anything else the hook cannot classify counts as code. Put all review fixes in one commit and end the turn. A commit whose hash `git` cannot find from the session folder (for example one made in a subagent's worktree) is not judged and passes. If the commit output has no hash (some tools shorten it), the session's newest commit is judged by `HEAD`; older ones, and any subagent commit, count as code. Personal skills count when the `npx skills` lock lists them as `mattpocock/skills`. The `mattpocock-skills` plugin's `implement` also arms the gate, and its `code-review` counts only where the personal one is absent. |
| `mattpocock-plugin-fallback` | PreToolUse (Skill), UserPromptExpansion | Keeps the `mattpocock-skills` plugin a fallback. Refuses a plugin skill while the personal one exists. Where it is absent, lets the plugin run and tells the user and the model. Sends a bare name the plugin provides to the plugin when no personal or project skill or command has that name. |
| `bash-guard` | PreToolUse (Bash) | Denies `cd` into another directory, `pkill -f` without a bracketed pattern, `find /`, `--root /` and `gh issue view` or `gh pr view` with `--comments`/`-c` and no `--json[=...]`, `--web` or `-w`. |
| `hooks-write-guard` | PreToolUse (Bash) | Denies a Bash command that writes to `~/.claude/hooks`. It matches the path in the raw command text, not a shell parse, so a script that builds the path at run time slips through. |
| `premise-guard` | PostToolUse, PostToolUseFailure (Bash) | After the third failure in a row of the same test or build command, points to `principle-attack-the-premise`. Keeps its counter in `<config dir>/state/desustack`. |
| `advisor-leak-audit` | SubagentStop | Warns, and appends to `<config dir>/advisor-leaks.log` (trimmed to 1000 lines past 1 MB), when a subagent called the advisor tool. |

`<config dir>` is `CLAUDE_CONFIG_DIR` when set, otherwise `~/.claude`.

Run the hook evals and the `grill-ui` tests with `bash plugins/desustack/tests/run.sh` (needs `python3`, `jq` and Node 20+). The full run takes about 25s.

For a faster inner loop, pass one or more filters. Each is a substring of a section name, OR-matched, and runs once in canonical order:

```bash
bash plugins/desustack/tests/run.sh gate            # implement-review-gate
bash plugins/desustack/tests/run.sh bash premise    # bash-guard and premise-guard
bash plugins/desustack/tests/run.sh hooks           # every section except grill-ui (about 6s)
bash plugins/desustack/tests/run.sh --list          # section names
```

An unknown flag or a filter that matches no section exits `2`. A filtered run ends with `FILTERED (...): N passed, M failed — not a full run`. Run the full suite, with no filter, before opening a PR.

## Agent

`Explore`: read-only search agent pinned to `claude-haiku-5-5`. Edit the `model` line in `agents/Explore.md` if that model is not available to you.

Plugin agents are namespaced, so this one is called `desustack:Explore` and does not replace the built-in `Explore`. To make the plain name `Explore` use these settings, copy `agents/Explore.md` to `~/.claude/agents/Explore.md`.

## Requirements

- `python3` on the PATH. The hooks are Python 3 scripts run directly through their shebang.
- Node 20 or newer and the mattpocock skills, for `grill-ui` only.
- Linux and macOS. Windows is untested: a `.py` file is not run through a shebang there.

## Install

```bash
claude plugin marketplace add snooptheone/desu-ai-plugins
claude plugin install desustack@desu-ai-plugins
```

If you already run any of these hooks from your own `settings.json`, remove those entries after enabling the plugin. Otherwise each hook runs twice: `premise-guard` warns twice and `advisor-leak-audit` logs each leak twice.

## Credit

The pull-request skills are adapted from [t3dotgg/tstack](https://github.com/t3dotgg/tstack) (MIT, Theo Browne). The `grill-ui` page and server are adapted from [jasonku09/grill-with-ui](https://github.com/jasonku09/grill-with-ui) (MIT, Jason Ku). The engineering skills are adapted from pstack by Lauren Tan, in [cursor/plugins](https://github.com/cursor/plugins/tree/main/pstack) (MIT). See [`NOTICE`](../../NOTICE), [`LICENSE-tstack`](LICENSE-tstack), [`LICENSE-grill-with-ui`](LICENSE-grill-with-ui) and [`LICENSE-pstack`](LICENSE-pstack).
