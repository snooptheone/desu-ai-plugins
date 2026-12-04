"""Where mattpocock's skills live: personal skills added with `npx skills` first, the
`mattpocock-skills` plugin only where the personal one is absent. Shared by two hooks.
"""
import json, os

PLUGIN = "mattpocock-skills"


def config_dir():
    return os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")


def skills_dir():
    return os.path.join(config_dir(), "skills")


def from_matt(name):
    """True if the personal skill `name` is the one `npx skills` installed from mattpocock/skills.

    shortcut: trusts the lock's source, a hand-edited SKILL.md still counts; compare skillFolderHash if that bites.
    """
    home = os.path.expanduser("~")
    state = os.environ.get("XDG_STATE_HOME")
    lock = os.path.join(state, "skills") if state else os.path.join(home, ".agents")
    try:
        with open(os.path.join(lock, ".skill-lock.json")) as f:
            source = json.load(f)["skills"][name]["source"]
    except (OSError, ValueError, KeyError, TypeError):
        return False
    installed = os.path.join(home, ".agents", "skills", name)
    return source == "mattpocock/skills" and os.path.realpath(os.path.join(skills_dir(), name)) == os.path.realpath(installed)


def _json(*path):
    try:
        with open(os.path.join(*path)) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _inside(path, folder):
    return bool(folder) and os.path.join(path, "").startswith(os.path.join(folder, ""))


def plugin_paths(cwd):
    """Install folders of the plugin loaded in `cwd`; empty when not installed there or the user disabled it."""
    enabled = _json(config_dir(), "settings.json").get("enabledPlugins") or {}
    installed = _json(config_dir(), "plugins", "installed_plugins.json").get("plugins") or {}
    return [r["installPath"] for key, records in installed.items()
            if key.startswith(PLUGIN + "@") and enabled.get(key) is not False
            for r in records if r.get("installPath")
            and (r.get("scope") in (None, "user") or _inside(cwd, r.get("projectPath")))]


def plugin_skills(cwd):
    """Names the plugin exposes: those its manifest lists, since the folder also holds unpublished ones."""
    return {os.path.basename(os.path.normpath(p))
            for root in plugin_paths(cwd)
            for p in _json(root, ".claude-plugin", "plugin.json").get("skills") or []}


def has_local(name, cwd):
    """True if a personal or project skill or command called `name` exists. Project ones load from
    `cwd` and every parent up to the repository root.
    """
    roots, folder = [config_dir()], os.path.abspath(cwd)
    while folder != os.path.expanduser("~"):
        roots.append(os.path.join(folder, ".claude"))
        parent = os.path.dirname(folder)
        if parent == folder or os.path.exists(os.path.join(folder, ".git")):
            break
        folder = parent
    return any(os.path.isfile(os.path.join(r, "skills", name, "SKILL.md"))
               or os.path.isfile(os.path.join(r, "commands", name + ".md")) for r in roots)
