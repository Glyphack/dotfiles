#!/usr/bin/env python3

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Log
# @raycast.mode silent
# @raycast.icon 📝
# @raycast.packageName Obsidian Tools
# @raycast.argument1 { "type": "text", "placeholder": "message" }
# @raycast.argument2 { "type": "text", "placeholder": "place", "optional": true }
# @raycast.argument3 { "type": "text", "placeholder": "from", "optional": true }

# Documentation:
# @raycast.author glyphack
# @raycast.description Log a timestamped message to today's section in the weekly Obsidian note

import json
import os
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import quote, urlencode

FISH_SHELL = os.environ["HOMEBREW_PREFIX"] + "/bin/fish"
OBSIDIAN_BUNDLE_ID = "md.obsidian"
PLUGIN_ID = "dots"
DEFAULT_DURATION_MIN = 30


def vault_with_plugin():
    """Return the name of the vault in fish's $vault, or None when the dots plugin is not on."""
    result = subprocess.run(
        [FISH_SHELL, "-lc", "echo $vault"], capture_output=True, text=True
    )
    path = Path(result.stdout.strip())
    try:
        enabled = json.loads((path / ".obsidian/community-plugins.json").read_text())
    except (OSError, ValueError):
        return None
    return path.name if PLUGIN_ID in enabled else None


def obsidian_is_frontmost():
    result = subprocess.run(
        ["osascript", "-e", "id of app (path to frontmost application as text)"],
        capture_output=True,
        text=True,
    )
    return result.stdout.strip() == OBSIDIAN_BUNDLE_ID


def fail(message):
    print(message)
    sys.exit(1)


def open_link(scheme, action, params):
    query = urlencode({key: value for key, value in params.items() if value}, quote_via=quote)
    result = subprocess.run(
        ["open", "-g", f"{scheme}://{action}?{query}"], capture_output=True, text=True
    )
    if result.returncode != 0:
        fail(f"Failed to open the {scheme} link: {result.stderr.strip()}")


def send_action(vault, name, params):
    """Run an action of the dots plugin in Obsidian."""
    params = {"vault": vault, **params}
    if not obsidian_is_frontmost():
        params["background"] = "1"
    open_link("obsidian", f"dots-{name}", params)


def start_unlogged(category, message, duration):
    """Start a session that runs only in the Hammerspoon 2 timer."""
    minutes = duration or str(DEFAULT_DURATION_MIN)
    if not minutes.isdecimal() or int(minutes) == 0:
        fail("Duration must be a positive whole number of minutes.")
    title = f"{category}: {message}" if message else category
    open_link(
        "hammerspoon2",
        "focus-start",
        {"title": title, "minutes": minutes, "start": int(time.time())},
    )
    print(f"{category} for {minutes} min, not logged")


def arg(i):
    return sys.argv[i].strip() if len(sys.argv) > i else ""


def log():
    vault = vault_with_plugin()
    if vault is None:
        fail("Not logged, the dots plugin is not in your Obsidian vault")
    send_action(vault, "log", {"message": arg(1), "place": arg(2), "from": arg(3)})
    print("Logged")


def track_time(category, message, duration):
    vault = vault_with_plugin()
    if vault is None:
        start_unlogged(category, message, duration)
        return
    params = {"category": category, "duration": duration, "message": message}
    send_action(vault, "track-time", params)


def continue_focus():
    vault = vault_with_plugin()
    if vault is None:
        open_link("hammerspoon2", "focus-continue", {})
        print("Continuing focus, not logged")
        return
    send_action(vault, "continue-focus", {})
    print("Continuing focus")


if __name__ == "__main__":
    log()
