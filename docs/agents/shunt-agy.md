# shunt-agy

`plugins/shunt-agy/` ships hooks, worker scripts, skills, and evals. See `plugins/shunt-agy/README.md` for user-facing behavior and environment variables.

## Invariants

- **Prerequisites.** Keep `shunt-agy` working with only `jq` and an authenticated `agy` CLI, with zero dependency on Spotify-internal tooling. Portability outside Spotify's internal platform is why this fork exists instead of using `shunt` directly.
- **Attribution.** Read `NOTICE` before editing `plugins/shunt-agy/hooks/` or `plugins/shunt-agy/scripts/`. `hooks/check-file-size`, `hooks/check-bash-read`, `scripts/bulk-read`, and `scripts/code-write` are adapted from Spotify's Apache-2.0 `shunt` plugin. Keep their source header comments and update `NOTICE` if the scope of reused code changes.
- **Hook output contract.** Follow the `PreToolUse` stdout contract in `docs/agents/claude-hooks.md`.

## Gotchas

- **Paired stream-json flags.** `agy --input-format stream-json` requires `--output-format stream-json`. Mixing it with `--output-format json` fails. `scripts/lib/worker.sh` parses the NDJSON stream for the line where `.event == "result"`.
- **Effort flag conflict.** `agy`'s Gemini Flash model names bake reasoning effort into the model name: `gemini-3.8-flash-high`, `gemini-3.8-flash-medium`, or `gemini-3.8-flash-low`. Passing `--effort` alongside those models conflicts and `agy` rejects the call. Keep `SHUNT_AGY_EFFORT` unset by default, and set it only for models that accept effort separately, such as `claude-sonnet-4-6` or `gpt-oss-120b-medium`.
- **Stdin transport.** Send worker input over stdin as a single `stream-json` event, `{"event":"user","message":{"content": ...}}`, not via `argv`. Stdin avoids `ARG_MAX`/`MAX_ARG_STRLEN` limits that the original Portal-CLI `aika.sh` had to work around. Do not revert to passing content via `-p "<content>"`.

## Validation

Run hook and transport evals before and after editing `hooks/` or `scripts/`, no `agy` auth needed:

```bash
bash plugins/shunt-agy/evals/run.sh
```

Run the end-to-end delegation benchmark when you have an authenticated `agy` CLI:

```bash
bash plugins/shunt-agy/evals/benchmark.sh
```

Run the real `claude` CLI integration test locally whenever Claude Code is upgraded or `hooks/` changes. It needs an authenticated `claude` and is not run in CI:

```bash
bash plugins/shunt-agy/evals/integration-test.sh
```

`evals/run.sh` validates hook stdout only against our local copy of the `PreToolUse` schema, so `integration-test.sh` is what catches Claude Code changing its accepted format. Exit codes:

- Exit 1 indicates a failure and keeps raw streams in a temp directory whose path it prints.
- Exit 2 means inconclusive because the model never called `Read` after 3 tries, not a bug.
- Exit 3 means the `stream-json` shape changed, with no `tool_result` or `hook_response` to inspect. Update `first_tool_result` and `hook_decisions`.
