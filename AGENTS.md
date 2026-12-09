# desu-ai-plugins

Marketplace repository for Claude Code plugins: `shunt-agy`, `unifi`, and `desustack`. New plugins live under `plugins/<name>/` and register in `.claude-plugin/marketplace.json`.

## Repo-wide invariants

- Keep source attribution headers when copying or closely mirroring third-party files, and update `NOTICE` whenever the scope of reused code changes.
- Keep docs and plugin metadata such as `description`, `author`, and `homepage` free of any implied Spotify or Google endorsement. This is an independent, unaffiliated project.
- Before committing code under `plugins/` or `scripts/`, run `bash scripts/static-check.sh` (`py_compile`, `node --check`, `shellcheck --severity=warning`; needs `python3`, `node`, `shellcheck`). CI runs it too.
- Never read or print `~/.config/desu-ai-plugins/unifi-vm.env` or run real-VM UniFi e2e scripts directly. Run only `bash plugins/unifi/tests/e2e/selftest.sh` and hand real-VM commands to the user.

## Plugin docs

Read the matching doc before editing, reviewing, or testing code under that plugin:

- **`plugins/shunt-agy/`.** Read `docs/agents/shunt-agy.md` for hooks, `agy` worker scripts, skills, and evals.
- **`plugins/unifi/`.** Read `docs/agents/unifi.md` for the MCP server, write-safety flow, private API, and e2e tests.
- **`plugins/desustack/`.** Read `docs/agents/desustack.md` for skills, Python hooks, `grill-ui`, and the Explore agent.

## Agent skills

### Issue tracker

Issues and specs live in GitHub Issues. See `docs/agents/issue-tracker.md`.

### Triage labels

Default triage role labels, plus the `bug` and `enhancement` categories. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context. See `docs/agents/domain.md`.
