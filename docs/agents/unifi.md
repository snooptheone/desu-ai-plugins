# unifi

`plugins/unifi/` ships a single-file, zero-dependency Node.js MCP server at `mcp/server.js` and a skill. See `plugins/unifi/README.md` for API modes, tool lists, and Proxmox test-VM setup.

## Invariants

- **Read tools.** Keep read tools GET-only, except `unifi_system_log` and `unifi_stats_query`, which are query-only POST requests with fixed body shapes built from checked values.
- **Private API allowlist.** `unifi_legacy_get` is local-mode only, masked, and limited to the `LEGACY_GET` allowlist. Never add settings, commands, or `rest/*` endpoints there because they carry secrets or perform writes.
- **Write safety flow.** Write tools exist only when `UNIFI_ENABLE_WRITES=true`, and every write goes through a plan tool followed by `unifi_apply_change`. That apply step checks a one-use code, the exact confirmation phrase, that the resource is unchanged since the plan, and that the change is logged before applying. Keep `_meta["anthropic/requiresUserInteraction"]` on `unifi_apply_change` so Claude Code always prompts the user. Never weaken this flow or add a write path that skips it.
- **Generic planner.** `unifi_plan_change` accepts only method and path pairs listed in `CHANGE_ROUTES`, derived from the API spec. Add new write operations to `CHANGE_ROUTES`, never around `unifi_apply_change`.

## E2E boundaries and gotchas

- **Agent-only command.** Run only `bash plugins/unifi/tests/e2e/selftest.sh` as an agent. It uses fake `ssh`, `curl`, and `docker` with no VM.
- **Real-VM scripts.** `run.sh`, `zbf-authkey`, `virtual-devices`, and `gateway-caps` use real credentials and the Proxmox VM. Hand the user the exact command and ask for the exit code and the last lines of output instead of running them directly.
- **Secrets handling.** Never read or print `~/.config/desu-ai-plugins/unifi-vm.env`. Pass keys hidden or to `curl` on stdin, never in `argv`.
- **ZFS snapshot rollback.** Proxmox on ZFS rolls back only to the newest snapshot, so when `UNIFI_ZBF_SNAPSHOT` is set, every run restores that snapshot.

## Validation

Unit tests:

```bash
node --test plugins/unifi/tests/*.test.js
```

E2E tooling selftest, which also checks `*.e2e.js` files for undeclared names via `dry-preload.js`, run after changing anything in `plugins/unifi/tests/e2e/`:

```bash
bash plugins/unifi/tests/e2e/selftest.sh
```
