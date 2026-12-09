# desustack

`plugins/desustack/` ships skills, original Python 3 hooks under `hooks/*.py`, and one read-only agent. See `plugins/desustack/README.md` for the skill and hook catalog.

## Invariants

- **Attribution and licenses.** Skills are adapted from `t3dotgg/tstack` and `pstack`, both MIT licensed, see `NOTICE`. Keep `LICENSE-tstack`, `LICENSE-pstack`, and the `NOTICE` entry when adding or changing adapted skills.
- **`grill-ui` editing notes.** `skills/grill-ui` adapts the page and server of `jasonku09/grill-with-ui`, MIT licensed under `LICENSE-grill-with-ui`. Read `plugins/desustack/skills/grill-ui/NOTES.md` before editing it.
- **Hook output contract.** Original hooks in `hooks/*.py` read JSON on stdin and follow the Claude Code output contracts in `docs/agents/claude-hooks.md` for `PreToolUse`, `Stop`, and `UserPromptExpansion`.

## Gotchas

- `plugins/desustack/hooks/mattpocock.py` is a shared Python module imported by two hooks, not a standalone hook.
- To test a modified `grill-ui` manually, run `node plugins/desustack/skills/grill-ui/server.mjs <command>` from the worktree. An installed copy under `~/.claude/plugins/cache/` is a released version and ignores local edits.

## Validation

Run hook evals and `grill-ui` server and markdown tests before and after editing `hooks/` or `skills/grill-ui/`, using `python3`, `jq`, and Node 20 or newer:

```bash
bash plugins/desustack/tests/run.sh
```

For a fast inner loop, pass a section filter: `run.sh hooks` (about 6s, skips `grill-ui`), `run.sh gate`, or `run.sh --list`. A filtered run prints `FILTERED ... not a full run`; run the unfiltered suite before a PR.
