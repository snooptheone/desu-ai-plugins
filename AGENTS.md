# desu-ai-plugins

A marketplace repo for Claude Code plugins. Currently ships three plugins:
`shunt-agy`, `unifi` and `desustack`.

## Repository structure

- `plugins/shunt-agy/` — the plugin itself: hooks, scripts, skills, and
  evals. See `plugins/shunt-agy/README.md` for what it does.
- `plugins/unifi/` — UniFi Network MCP server (`mcp/server.js`, one Node.js file, no
  dependencies) plus a skill. Read tools are GET-only, except `unifi_system_log` and `unifi_stats_query` (POSTs that only query,
  each with a fixed body shape built from checked values). The private-API reads (`unifi_legacy_get`) are an allowlist (`LEGACY_GET`), local mode only,
  masked; do not add settings, commands or `rest/*` there, they carry secrets and writes. Write tools exist only when
  `UNIFI_ENABLE_WRITES=true` and always go plan -> `unifi_apply_change` (one-use code, exact
  confirmation phrase, resource unchanged, change logged first), and `unifi_apply_change` stays flagged
  `_meta["anthropic/requiresUserInteraction"]` so Claude Code always prompts the person. Do not weaken that flow, and
  do not add a write that skips it. `unifi_plan_change` is the generic planner: it accepts only the
  method + path pairs in `CHANGE_ROUTES` (taken from the API spec); a new write operation goes there,
  never around `unifi_apply_change`. Tests: `node --test plugins/unifi/tests/*.test.js`; CI runs them on Linux (Node 18 and 22) and must pass
  before a PR is merged. macOS and Windows are not tested yet.
- `plugins/desustack/` — skills, Python hooks and one agent. The skills are adapted from t3dotgg/tstack and pstack (both MIT, see `NOTICE`); keep the license files and the `NOTICE` entry when adding or changing adapted skills. `skills/grill-ui` adapts the page and server of jasonku09/grill-with-ui (MIT): its method stays in mattpocock's `grilling` and `domain-modeling`, a page send never authorizes anything outside the grill, and `tests/grill-ui/page-markdown.test.mjs` tests the markdown renderer straight from `page.html`. The hooks (`hooks/*.py`) are original, read JSON on stdin and follow the PreToolUse output format described under the gotchas below.
- `.claude-plugin/marketplace.json` — exposes this repo as a Claude Code
  marketplace (`claude plugin marketplace add snooptheone/desu-ai-plugins`).
- `NOTICE` — third-party attribution. Read this before touching anything
  under `plugins/shunt-agy/hooks/` or `plugins/shunt-agy/scripts/` — those
  files are adapted from Spotify's Apache-2.0 `shunt` plugin.
- `LICENSE` — Apache License 2.0, applies to the whole repo.

## Design rules

- Additional plugins live under `plugins/<name>/` and get registered in
  `.claude-plugin/marketplace.json`.
- `shunt-agy` must keep working with only `jq` and an authenticated `agy`
  CLI as prerequisites — no dependency on any Spotify-internal tooling.
  That's the entire reason this fork exists instead of just using `shunt`.
- Preserve attribution: if you copy or closely mirror another Apache-2.0
  project's file (as `hooks/check-file-size`, `hooks/check-bash-read`, and
  the `bulk-read`/`code-write` scripts do from Spotify's `shunt`), keep the
  header comment noting where it came from and update `NOTICE` if the scope
  of what was reused changes.
- Don't imply Spotify or Google endorsement anywhere in docs or plugin
  metadata (descriptions, `author`, `homepage`). This is an independent,
  unaffiliated adaptation.

## Known gotchas (learned the hard way, don't re-break these)

- `agy --input-format stream-json` **requires** `--output-format
  stream-json` — mixing it with `--output-format json` fails. The worker
  script parses the NDJSON stream for the line where `.event == "result"`.
- `agy`'s Gemini Flash model names bake reasoning effort into the name
  itself (`gemini-3.8-flash-high|medium|low`). Passing `--effort` alongside
  one of those conflicts and agy rejects the call. `SHUNT_AGY_EFFORT` is
  left unset by default for exactly this reason — only set it for models
  that take effort as a separate parameter (e.g. `claude-sonnet-4-6`,
  `gpt-oss-120b-medium`).
- `plugins/desustack/hooks/mattpocock.py` is a module two hooks share, not a hook. The output shape below is for
  PreToolUse: `Stop` and `UserPromptExpansion` block with a top-level `decision`/`reason`.
- Hooks must print **nothing** to allow, and to block print
  `{"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
  "permissionDecisionReason": "..."}}`. The old `{"decision": "allow"|"block"}` shape is
  rejected by current Claude Code ("Hook JSON output validation failed").
- The worker's input travels over stdin as a single stream-json event
  (`{"event":"user","message":{"content": ...}}`), not argv — this avoids
  `ARG_MAX`/`MAX_ARG_STRLEN` limits that the original Portal-CLI-based
  `aika.sh` had to work around explicitly. Keep it this way; don't
  "simplify" back to passing content via `-p "<content>"`.

## Validation

```bash
# Hook + transport evals (65 cases, no agy access needed, ~1s):
bash plugins/shunt-agy/evals/run.sh

# End-to-end delegation + token-savings benchmark (needs authenticated agy):
bash plugins/shunt-agy/evals/benchmark.sh
```

`evals/run.sh` covers `check-file-size` and `check-bash-read` (22 and 18 cases; the original 17 each are ported from
Spotify's `shunt` evals) plus `scripts/lib/worker.sh`'s transport plumbing and the script flag/fence handling (25 cases against
a stubbed `agy` binary in `evals/transport-evals.sh`) — including regression cases for both
bugs already hit once in this repo (the `--effort`/model-name conflict, and stream-json
input requiring stream-json output). Run it before touching anything under `hooks/` or
`scripts/`.

CI (`.github/workflows/ci.yml`) runs `evals/run.sh` on every PR; it needs no `agy` auth.

The `desustack` hooks have their own evals: `bash plugins/desustack/tests/run.sh` (needs `python3`, `jq` and Node 20+; CI runs it too).
It also runs the `grill-ui` server and markdown tests. Run it before touching anything under `plugins/desustack/hooks/` or
`plugins/desustack/skills/grill-ui/`.

To try a changed `grill-ui` by hand, run `node plugins/desustack/skills/grill-ui/server.mjs <command>` from the worktree.
An installed copy under `~/.claude/plugins/cache/` is a released version and ignores your edits.

### unifi end-to-end harness (`plugins/unifi/tests/e2e/`)

`run.sh` restores a Proxmox snapshot of a UniFi OS test VM, runs the `*.e2e.js` files against it, restores again and
powers the VM off; the settings (VM id, API key, root password, snapshot names) live in
`~/.config/desu-ai-plugins/unifi-vm.env`, mode 600, outside the repo.

- An agent runs only `bash plugins/unifi/tests/e2e/selftest.sh` (fake `ssh`, `curl` and `docker`, no VM; CI runs it too).
  `run.sh`, `zbf-authkey`, `virtual-devices` and `gateway-caps` use the user's real credentials and VM: hand the user the
  exact command and ask for the exit code and the last lines.
- Never read or print the settings file. Keys are typed hidden, or go to curl on stdin; they never appear in argv.
- Proxmox on ZFS rolls back only to the newest snapshot, so with `UNIFI_ZBF_SNAPSHOT` set every run restores that one.
- After changing anything in `tests/e2e/`, run the selftest; a change to a `*.e2e.js` file is also checked there for
  undeclared names (`dry-preload.js`).


`run.sh` also validates every hook's stdout against the PreToolUse schema Claude Code
accepts, so a format drift fails the suite even if allow/block still matches. That check
only proves the output matches *our copy* of the schema. An integration test against the
real `claude` CLI (load the plugin, read a >350-line file, confirm no "Hook JSON output
validation failed" in the log) is the only thing that catches the CLI changing its format.
It needs an authenticated `claude`, so it must be run **locally**, not in CI — do it
whenever Claude Code is upgraded or `hooks/` changes: `bash plugins/shunt-agy/evals/integration-test.sh`.
Exit 2 means inconclusive (the model never called Read after 3 tries), not a bug; exit 1 keeps
the raw streams in a temp dir whose path it prints. Exit 3 means the stream-json shape changed
(no tool_result or hook_response to inspect): update `first_tool_result`/`hook_decisions`.

## Agent skills

### Issue tracker

Issues and specs live in GitHub Issues. See `docs/agents/issue-tracker.md`.

### Triage labels

Default triage role labels, plus the `bug` and `enhancement` categories. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context. See `docs/agents/domain.md`.
