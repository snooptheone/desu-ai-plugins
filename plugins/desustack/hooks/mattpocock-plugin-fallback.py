#!/usr/bin/env python3
"""PreToolUse (Skill) and UserPromptExpansion: keep the `mattpocock-skills` plugin a fallback.

A plugin skill is refused while the personal one exists. Where it is absent the plugin runs, and the
user is always told. A bare name the plugin provides, with no personal or project skill or command behind
it, is sent to the plugin, so `code-review` never falls through to the built-in review.
Fails open, but says it could not check.
"""
import json, os, sys

PREFIX = "mattpocock-skills:"


def notice(event, name, cwd):
    from mattpocock import has_local

    base = name[len(PREFIX):]
    text = f"USING THE PLUGIN: `{name}` comes from the mattpocock-skills plugin because the personal skill from mattpocock/skills is absent."
    if has_local(base, cwd):
        text += f" Note: your local `{base}` did not come from mattpocock/skills."
    return {"systemMessage": text, "hookSpecificOutput": {
        "hookEventName": event,
        "additionalContext": f"{text} You MUST say this to the user in your reply, naming the skill and the plugin.",
    }}


def deny(reason):
    return {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                   "permissionDecisionReason": reason}}


def decide(d):
    from mattpocock import from_matt, has_local, plugin_skills

    event, cwd = d.get("hook_event_name"), d.get("cwd") or "."
    if event == "UserPromptExpansion":
        name = d.get("command_name") or ""
        if not name.startswith(PREFIX):
            return None
        base = name[len(PREFIX):]
        if from_matt(base):
            return {"decision": "block", "reason": f"The personal skill `{base}` exists: type /{base}. The plugin is only a fallback."}
        return notice(event, name, cwd)
    name = (d.get("tool_input") or {}).get("skill") or ""
    if name.startswith(PREFIX):
        base = name[len(PREFIX):]
        if from_matt(base):
            return deny(f"The personal skill `{base}` exists: call the Skill `{base}` instead (if only the user may "
                        f"run it, ask them to type /{base}). The plugin is only a fallback.")
        return notice("PreToolUse", name, cwd)
    if name not in plugin_skills(cwd) or has_local(name, cwd):
        return None
    return deny(f"No personal skill `{name}` here: call the Skill `{PREFIX}{name}` (plugin fallback; if only the "
                f"user may run it, ask them to type /{PREFIX}{name}) and tell the user you are using the plugin.")


try:
    out = decide(json.load(sys.stdin))
    if out:
        print(json.dumps(out))
except Exception as e:
    print(json.dumps({"systemMessage": f"mattpocock-plugin-fallback.py failed ({e!r}): could not check whether a skill comes from the mattpocock-skills plugin."}))
