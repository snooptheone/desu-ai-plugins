# Keep plugin agent docs under docs/agents instead of inside plugin directories

We place per-plugin agent instructions at `docs/agents/<plugin>.md` (with shared Claude hook rules at `docs/agents/claude-hooks.md`) and point to them from root `AGENTS.md`, rather than nesting `plugins/<name>/AGENTS.md`. Each plugin's `./plugins/<name>` directory ships intact into users' installed plugin caches through `.claude-plugin/marketplace.json`, and CI requires a plugin version bump whenever tracked files outside `evals/`, `tests/`, and `README.md` change inside a plugin directory. Keeping maintainer-only agent docs under `docs/agents/` avoids shipping them to end users, avoids unrelated plugin version bumps, and relies on explicit pointers that work uniformly across coding agents instead of client-specific nested-file discovery.

## Considered options

- **Nested `plugins/<name>/AGENTS.md`.** Auto-discovered by some agents when working inside a plugin directory, and co-located with plugin code. Rejected because marketplace packaging bundles `./plugins/<name>` into installed caches, edits would either trigger spurious plugin version bumps or require widening CI's exclusion list, and nested `AGENTS.md` discovery varies across agents.
- **Single root `AGENTS.md`.** Zero indirection and guaranteed to load on every turn. Rejected because plugin-specific gotchas and safety rules grow linearly with plugin count and spend context on every unrelated turn.
