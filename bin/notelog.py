#!/usr/bin/env python3

# @raycast.schemaVersion 1
# @raycast.title Log to Note
# @raycast.mode silent
# @raycast.icon 🗒️
# @raycast.packageName Obsidian Tools
# @raycast.argument1 { "type": "text", "placeholder": "message" }
# @raycast.argument2 { "type": "dropdown", "placeholder": "note", "data": [{ "title": "Setup", "value": "Setup.md" }, { "title": "Devlogs", "value": "Devlogs.md" }] }
# @raycast.author glyphack
# @raycast.description Add a checkbox to the top of the list in the chosen Obsidian note

# /// script
# requires-python = ">=3.9"
# dependencies = []
# ///

from __future__ import annotations

import os
import subprocess
import sys
from dataclasses import dataclass
from datetime import date
from pathlib import Path

FISH_SHELL = os.environ["HOMEBREW_PREFIX"] + "/bin/fish"


def get_vault_path():
    result = subprocess.run(
        [FISH_SHELL, "-lc", "echo $vault"],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        print(f"Fish exited with {result.returncode}: {result.stderr.strip()}")
        sys.exit(1)
    if not result.stdout.strip():
        print("$vault is empty or not set in fish")
        sys.exit(1)
    return Path(result.stdout.strip())


@dataclass
class Note:
    path: Path

    def add_task(self, message: str, day: date):
        task = f"- [ ] {message} ({day.isoformat()})\n"
        if not self.path.exists():
            self.path.write_text(task)
            return

        lines = self.path.read_text().splitlines(keepends=True)
        start = self.body_start(lines)
        for i in range(start, len(lines)):
            if lines[i].startswith("- "):
                lines.insert(i, task)
                self.path.write_text("".join(lines))
                return

        if lines and not lines[-1].endswith("\n"):
            lines[-1] += "\n"
        lines.append(task)
        self.path.write_text("".join(lines))

    @staticmethod
    def body_start(lines: list[str]):
        if not lines or lines[0].strip() != "---":
            return 0
        for i in range(1, len(lines)):
            if lines[i].strip() == "---":
                return i + 1
        return 0


def main():
    message = sys.argv[1].strip()
    note = Note(get_vault_path() / sys.argv[2])
    note.add_task(message, date.today())
    print(f"Added to {note.path.stem}")


if __name__ == "__main__":
    main()
