# Claude Code hooks

Hook scripts receive event payloads as JSON on stdin. The required stdout shape depends on the hook event.

## PreToolUse

Print nothing to stdout to allow the tool call.

To block the tool call, print:

```json
{"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "..."}}
```

Current Claude Code rejects the legacy `{"decision": "allow"|"block"}` shape with `"Hook JSON output validation failed"`.

## Stop and UserPromptExpansion

`Stop` and `UserPromptExpansion` hooks block with a top-level `{"decision": "block", "reason": "..."}` object instead of `hookSpecificOutput`.
