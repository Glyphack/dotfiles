#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13"
# dependencies = ["llm>=0.16"]
# ///
"""
Learn the words in Reading/Words.md of the Obsidian vault.

    words.py meanings      look up each word that has no meaning yet
    words.py anki          add the words that have a meaning to Anki
    words.py import FILE   take the words of an old synced_words.json

The vault is the folder in the variable vault. Anki has to be open, with the
AnkiConnect add-on.
"""

import argparse
import json
import os
import re
import string
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass, replace
from pathlib import Path

import llm

RULE = "***"
RULE_LINE = re.compile(r"^\*\*\*[ \t\r]*$", re.MULTILINE)
ENTRY = re.compile(r"((?:>[^\n]*(?:\n|$))+)\s*(?:Context:([^\n]*))?(.*)", re.DOTALL)

ANKI_CONNECT_URL = "http://localhost:8765"
DECK_NAME = "Learn Words"
MODEL_NAME = "Basic"

PROMPT_TEMPLATE = """I am a native Persian speaker trying to learn English.

Your task is to only help with translation and definition lookup of the asked words. Nothing else.

Translate the English word or phrase "{phrase}" to Persian.
If there are multiple meanings provide all of them and the context each one is used.

The output must only be:
The pronunciation of the english word or phrase in english. For example for library write: lahy-brer-ee.
The phonetic. For example for library write: /ˈlaɪ.brər.i/
the meaning in persian.
The meaning in english. Explain it for uncommon or old words and phrases.
Example sentence showing how the word is used.

For example when the word is "Bellicose":

bel-i-kohs
/ˈbɛl.ɪ.koʊs/
ستیزه‌جو
"Bellicose" is an adjective used to describe someone who is eager to fight or prone to aggression and hostility.
Bellicose hockey players who seem to spend more time fighting than playing
"""


@dataclass
class Word:
    text: str
    context: str
    meaning: str

    @staticmethod
    def parse(block: str) -> "Word | None":
        match = ENTRY.fullmatch(block.strip())
        if not match:
            return None
        quote, context, meaning = match.groups()
        lines = [line.removeprefix(">").strip() for line in quote.split("\n")]
        return Word("\n".join(lines).strip(), (context or "").strip(), meaning.strip())

    def block(self) -> str:
        """The text between two rules. A meaning cannot have a line that ends it early."""
        parts = ["\n".join(f"> {line}".rstrip() for line in self.text.split("\n"))]
        if self.context:
            parts.append(f"Context: {self.context}")
        if self.meaning:
            meaning = RULE_LINE.sub(r"\\*\\*\\*", self.meaning)
            parts.append(re.sub(r"^Context:", r"\\Context:", meaning, flags=re.MULTILINE))
        return "\n\n" + "\n\n".join(parts) + "\n\n"


@dataclass
class WordList:
    path: Path
    text: str

    @staticmethod
    def load(path: Path) -> "WordList":
        return WordList(path, path.read_text(encoding="utf-8") if path.exists() else "")

    def words(self) -> list[Word]:
        blocks = RULE_LINE.split(self.text)
        return [word for block in blocks if (word := Word.parse(block))]

    def set_meaning(self, text: str, meaning: str) -> None:
        blocks = RULE_LINE.split(self.text)
        for i, block in enumerate(blocks):
            word = Word.parse(block)
            if word and word.text == text and not word.meaning:
                blocks[i] = replace(word, meaning=meaning.strip()).block()
        self.text = RULE.join(blocks)

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        # Obsidian and iCloud leave names with a dot in front alone.
        draft = self.path.with_name(".words.tmp")
        draft.write_text(self.text, encoding="utf-8")
        draft.replace(self.path)


def ask_openai(prompt: str) -> str:
    model = llm.get_model("gpt-4o-mini")
    model.key = os.environ["OPENAI_API_KEY"]
    return model.prompt(prompt).text()


def ask_claude(prompt: str) -> str:
    result = subprocess.run(
        ["claude", "-p", "--model", "sonnet"],
        input=prompt,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise RuntimeError(f"claude command failed: {result.stderr.strip()}")
    return result.stdout


LLMS = {"claude": ask_claude, "openai": ask_openai}


def add_meanings(path: Path, llm_name: str) -> None:
    waiting = [word.text for word in WordList.load(path).words() if not word.meaning]
    for text in waiting:
        print(f"Looking up: {text}")
        meaning = LLMS[llm_name](PROMPT_TEMPLATE.format(phrase=text))
        # Read again, because the note can change during the lookup.
        word_list = WordList.load(path)
        word_list.set_meaning(text, meaning)
        word_list.save()
    print(f"Meanings added: {len(waiting)}")


def ask_anki(action: str, **params):
    body = json.dumps({"action": action, "version": 6, "params": params}).encode()
    request = urllib.request.Request(
        ANKI_CONNECT_URL, data=body, headers={"Content-Type": "application/json"}
    )
    try:
        with urllib.request.urlopen(request) as response:
            answer = json.load(response)
    except urllib.error.URLError as error:
        sys.exit(f"Anki does not answer. Is it open, with AnkiConnect? {error}")
    if answer["error"]:
        raise RuntimeError(answer["error"])
    return answer["result"]


def add_to_anki(path: Path) -> None:
    ask_anki("createDeck", deck=DECK_NAME)
    note_ids = ask_anki("findNotes", query=f'deck:"{DECK_NAME}"')
    notes = ask_anki("notesInfo", notes=note_ids)
    known = {note["fields"]["Front"]["value"] for note in notes}

    added = 0
    for word in WordList.load(path).words():
        if not word.meaning or word.text in known:
            continue
        note = {
            "deckName": DECK_NAME,
            "modelName": MODEL_NAME,
            "fields": {"Front": word.text, "Back": word.meaning},
            "tags": [],
        }
        try:
            ask_anki("addNote", note=note)
            added += 1
        except RuntimeError as error:
            print(f"Could not add {word.text}: {error}")
    print(f"Flashcards added: {added}")


def import_json(path: Path, json_path: Path) -> None:
    """Put the words of an old synced_words.json into the note. Running it again is safe."""
    old_words = json.loads(json_path.read_text(encoding="utf-8"))["words"]
    word_list = WordList.load(path)
    known = {word.text.lower(): word for word in word_list.words()}
    blocks, filled, skipped = [], 0, 0
    for text, meaning in old_words.items():
        text = "\n".join(line.strip() for line in text.strip(string.punctuation).split("\n")).strip()
        # Readwise's own mark for a word.
        meaning = re.sub(r"^\s*\.+w\b", "", meaning).strip()
        word = known.get(text.lower())
        if not word:
            word = known[text.lower()] = Word(text, "", meaning)
            blocks.append(word.block())
        elif not word.meaning:
            word_list.set_meaning(word.text, meaning)
            filled += 1
        else:
            skipped += 1
    if blocks:
        text = word_list.text.rstrip()
        if not RULE_LINE.fullmatch(text.split("\n")[-1]):
            text = f"{text}\n\n{RULE}".lstrip()
        word_list.text = text + "".join(block + RULE for block in blocks) + "\n"
    word_list.save()
    print(f"Words added: {len(blocks)}, given a meaning: {filled}, already there: {skipped}")


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True)
    meanings = commands.add_parser("meanings")
    meanings.add_argument("--llm", choices=LLMS, default="claude")
    commands.add_parser("anki")
    commands.add_parser("import").add_argument("file", type=Path)
    args = parser.parse_args()

    vault = Path(os.environ.get("vault", ""))
    if not (vault / ".obsidian").is_dir():
        sys.exit("The variable vault has to be the folder of your Obsidian vault.")
    path = vault / "Reading" / "Words.md"

    if args.command == "meanings":
        add_meanings(path, args.llm)
    elif args.command == "anki":
        add_to_anki(path)
    elif args.command == "import":
        import_json(path, args.file)


if __name__ == "__main__":
    main()
