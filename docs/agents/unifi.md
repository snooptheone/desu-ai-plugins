# unifi

`plugins/unifi/` ships a single-file, zero-dependency Node.js MCP server at `mcp/server.js` and a skill. See `plugins/unifi/README.md` for API modes, tool lists, and Proxmox test-VM setup.

Write-safety flow, read-only and allowlist rules: `CODING_STANDARDS.md`, section `unifi`. Read it before editing `mcp/server.js`.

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
