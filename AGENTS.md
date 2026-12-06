# desu-ai-plugins

Marketplace repository for Claude Code plugins (`shunt-agy`, `unifi`, and `desustack`). New plugins live under `plugins/<name>/` and register in `.claude-plugin/marketplace.json`.

## Repo-wide invariants

- Keep source attribution headers when copying or closely mirroring third-party files, and update `NOTICE` whenever the scope of reused code changes.
- Keep docs and plugin metadata (`description`, `author`, `homepage`) free of any implied Spotify or Google endorsement. This is an independent, unaffiliated project.
- Never read or print `~/.config/desu-ai-plugins/unifi-vm.env` or run real-VM UniFi e2e scripts directly. Run only `bash plugins/unifi/tests/e2e/selftest.sh` and hand real-VM commands to the user.

## Plugin docs

Read the matching doc before editing, reviewing, or testing code under that plugin:

- `plugins/shunt-agy/` (hooks, `agy` worker scripts, skills, evals). Read `docs/agents/shunt-agy.md` before editing or testing.
- `plugins/unifi/` (MCP server, write-safety flow, private API, e2e tests). Read `docs/agents/unifi.md` before editing or testing.
- `plugins/desustack/` (skills, Python hooks, `grill-ui`, Explore agent). Read `docs/agents/desustack.md` before editing or testing.

## Agent skills

### Issue tracker

Issues and specs live in GitHub Issues. See `docs/agents/issue-tracker.md`.

### Triage labels

Default triage role labels, plus the `bug` and `enhancement` categories. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context. See `docs/agents/domain.md`.
