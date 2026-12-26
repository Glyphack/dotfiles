# /// script
# requires-python = ">=3.11"
# dependencies = ["websocket-client"]
# ///
"""Prepares the Notes Obsidian app for one vault.

The app gets its own data folder, and its own settings folder inside the vault,
so the normal Obsidian and its settings are not touched.

Usage: uv run setup_obsidian.py <vault folder>
"""

import json
import os
import shutil
import subprocess
import sys
import time
import urllib.request
from dataclasses import dataclass
from pathlib import Path

import websocket

HERE = Path(__file__).resolve().parent
APP = Path.home() / "Applications/Notes Obsidian.app"
DATA_DIR = Path.home() / "Library/Application Support/notes-obsidian"
VAULT_ID = "f10a7000000000e5"
CONFIG_DIR = ".obsidian-float"
NOTES_DIR = "quick"
FIRST_NOTE = "Quick note.md"
DEBUG_PORT = 9347
START_TIMEOUT_SECONDS = 30


@dataclass
class NotesObsidian:
    vault: Path

    def is_ready(self) -> bool:
        """Whether the app already has this vault and no other."""
        saved = DATA_DIR / "obsidian.json"
        if not saved.is_file() or not (self.vault / CONFIG_DIR).is_dir():
            return False
        vaults = json.loads(saved.read_text()).get("vaults", {})
        return {key: entry["path"] for key, entry in vaults.items()} == {VAULT_ID: str(self.vault)}

    def write_settings(self) -> None:
        config = self.vault / CONFIG_DIR
        shutil.copytree(HERE / "obsidian", config, dirs_exist_ok=True)
        (config / "gitignore").rename(config / ".gitignore")

        notes = self.vault / NOTES_DIR
        notes.mkdir(exist_ok=True)
        (notes / FIRST_NOTE).touch()

    def write_style(self) -> None:
        shutil.copytree(HERE / "obsidian/snippets", self.vault / CONFIG_DIR / "snippets", dirs_exist_ok=True)

    def use_own_config_dir(self) -> None:
        """Obsidian keeps the name of the settings folder in its browser
        storage, so the app is started once with no vault to write it there."""
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        (DATA_DIR / "obsidian.json").write_text("{}")
        process = subprocess.Popen(
            [
                APP / "Contents/MacOS/Obsidian",
                f"--user-data-dir={DATA_DIR}",
                f"--remote-debugging-port={DEBUG_PORT}",
                "--use-mock-keychain",
            ],
            env={**os.environ, "DYLD_INSERT_LIBRARIES": str(APP / "Contents/Frameworks/float.dylib")},
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            self._set_storage(f"{VAULT_ID}-config", CONFIG_DIR)
            # The browser writes its storage to disk a little later.
            time.sleep(6)
        finally:
            process.terminate()
            process.wait(timeout=20)

    def _set_storage(self, key: str, value: str) -> None:
        page = websocket.create_connection(self._page_url(), suppress_origin=True, timeout=START_TIMEOUT_SECONDS)
        self._wait_until_loaded(page)
        code = f"localStorage.setItem({json.dumps(key)}, {json.dumps(value)}); localStorage.getItem({json.dumps(key)})"
        answer = self._evaluate(page, code)
        page.close()
        if answer["result"]["result"].get("value") != value:
            raise RuntimeError(f"Obsidian did not save the settings folder: {answer}")

    def _wait_until_loaded(self, page: websocket.WebSocket) -> None:
        """A new page is listed with its address while it is still empty, and
        an empty page has no storage."""
        deadline = time.monotonic() + START_TIMEOUT_SECONDS
        while time.monotonic() < deadline:
            answer = self._evaluate(page, "location.protocol")
            if answer["result"]["result"].get("value") == "app:":
                return
            time.sleep(0.1)
        raise TimeoutError("Notes Obsidian did not load its first page")

    def _evaluate(self, page: websocket.WebSocket, code: str) -> dict:
        page.send(json.dumps({"id": 1, "method": "Runtime.evaluate", "params": {"expression": code}}))
        return json.loads(page.recv())

    def _page_url(self) -> str:
        deadline = time.monotonic() + START_TIMEOUT_SECONDS
        while time.monotonic() < deadline:
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{DEBUG_PORT}/json") as response:
                    pages = json.load(response)
            except OSError:
                pages = []
            for page in pages:
                if page["url"].startswith("app://obsidian.md/"):
                    return page["webSocketDebuggerUrl"]
            time.sleep(0.3)
        raise TimeoutError("Notes Obsidian did not start")

    def open_vault_on_start(self) -> None:
        vaults = {VAULT_ID: {"path": str(self.vault), "ts": int(time.time() * 1000), "open": True}}
        (DATA_DIR / "obsidian.json").write_text(json.dumps({"vaults": vaults}))


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    vault = Path(sys.argv[1]).expanduser().resolve()
    if not vault.is_dir():
        sys.exit(f"{vault} is not a folder")
    if not APP.is_dir():
        sys.exit(f"{APP} is missing, run build.sh first")

    obsidian = NotesObsidian(vault)
    if obsidian.is_ready():
        obsidian.write_style()
        print(f"Notes Obsidian already uses {vault}, updated its style")
        return
    obsidian.write_settings()
    obsidian.use_own_config_dir()
    obsidian.open_vault_on_start()
    print(f"Ready. Notes go in {vault / NOTES_DIR}")


if __name__ == "__main__":
    main()
