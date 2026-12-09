# Coding standards

Review judgement calls that linters and CI cannot check. Implementation navigation lives in
`AGENTS.md` and `docs/agents/`; PR workflow lives in `CONTRIBUTING.md`.

## Repo-wide

### Cross-file consistency

- A change to plugin behavior, tools, CLI flags or prerequisites updates `plugins/<name>/README.md` in the same PR.
- A change to a plugin's public capabilities updates its `description` and other metadata in `.claude-plugin/marketplace.json`.

### Attribution and endorsement

- Keep source attribution headers and vendored license files when adding or changing adapted code.
- Update `NOTICE` when the scope of reused code changes.
- No doc or plugin metadata (`description`, `author`, `homepage`) implies Spotify or Google endorsement. This is an independent, unaffiliated project.

### Code and tests

- Respect each plugin's language and dependency boundary. A new plugin may pick its own, and its README says what it requires.
- No speculative configuration knobs. A new env var solves a problem that exists today.
- A test that starts a process fails within a bounded time, so a crashed child fails the test instead of hanging the run.
- Every assertion can fail: no condition that holds for any value (`a || b || c` covering all cases), no skip that hides the case the test names.
- A test holds a resource (a port, a file) until its assertion is done. It never releases one and expects to get the same one back.

### Claude Code hooks

- Output matches the contract in `docs/agents/claude-hooks.md` for the hook event. A shape Claude Code rejects is a bug.
- Every hook fails open on an unexpected error. A guard that blocks on its own crash stops unrelated work.
- Flow and write guards (`hooks-write-guard.py`, `implement-review-gate.py`, `mattpocock-plugin-fallback.py`) emit a `systemMessage` saying the guard is off when they fail open.
- A high-frequency guard (`bash-guard.py`, `quiet-output.py`, `premise-guard.py`) may fail open silently, since a warning would repeat on every command. A new hook follows the same split: a guard that runs once per flow or write warns, one that runs on every command may stay silent.

## Per plugin

### `unifi`

- Read tools stay read-only: GET only, except the two query `POST`s (`unifi_system_log`, `unifi_stats_query`) with fixed body shapes.
- `unifi_legacy_get` stays local-mode only, masked and limited to the `LEGACY_GET` allowlist. No settings, commands or `rest/*` endpoints.
- Write tools exist only when `UNIFI_ENABLE_WRITES=true`, and every operation is listed in `CHANGE_ROUTES`.
- Every write goes through `unifi_plan_change` then `unifi_apply_change`. Apply keeps all its checks (see `plugins/unifi/README.md`) and `_meta["anthropic/requiresUserInteraction"]`. No write path skips it.

### `shunt-agy`

- Zero dependencies beyond `jq` and an authenticated `agy` CLI. Nothing that needs Spotify-internal tooling.
- Worker input goes over stdin as `stream-json`, never through `argv`.
- Keep the Spotify `shunt` attribution headers on the adapted files and their scope in `NOTICE`.

### `desustack`

- Keep `LICENSE-tstack`, `LICENSE-pstack`, `LICENSE-grill-with-ui` and the `NOTICE` entries for every adapted skill.
- Shared helper modules (`mattpocock.py`) stay separate from hook entrypoints.
- Hooks follow the fail-open rules above.

## Intentional patterns

Do not flag these against the baseline smells:

- Single-file, zero-dependency Node servers (`plugins/unifi/mcp/server.js`, `plugins/desustack/skills/grill-ui/server.mjs`). File length, or *Divergent Change* because they are one file, is not a finding.
- Standalone Bash and Python hooks and scripts without a framework. Simple inline logic beats a speculative abstraction.

## Covered by CI

Skip these in review: valid JSON, manifest name and version parity, plugin version bumps, and the `shunt-agy`, `desustack` and `unifi` test suites.
