# Bench

Checks the reading part of Dots in the real Obsidian for Linux, with a scratch vault, its own user data folder and its own screen (Xvfb on `:98`). `lib.mjs` starts the app and drives it over its DevTools port (9333).

Put the app in `app/` once. The bench does not run on the AppImage, use the `tar.gz` of the same release:

```bash
mkdir -p app && curl -L https://github.com/obsidianmd/obsidian-releases/releases/download/v1.16.2/obsidian-1.16.2-arm64.tar.gz | tar xz -C app
```

Then:

```bash
./run.sh check   # duplicates, reading mode, highlights, jumps, position, Base
./run.sh phone   # the same app as a phone, with touch and without Node
./run.sh links   # links: a local server with good and bad pages, then about 20 real ones
./run.sh traps   # pages that try to do something: links to other apps, code, another site's name, a page the app gets stuck on
./run.sh sync    # the sync with the real server code: every message, cuts halfway, leaving and quitting, no server
```

Each builds Dots first, from `../../obsidian` or the folder in `DOTS`. Each starts with an empty vault in `vault/`, leaves its screenshots in `shots/` and stops what it started.

`sync` runs the server of `../api`, or of the folder in `WORKER`, on a made up token with an empty database in `data-server-0/`. It needs `npm install` there once. In front of it is a small server that cuts the line, holds a request or gives a wrong answer.

Emulation is not an iPhone: the menu of iOS above a selection, the share sheet and iCloud can only be checked by hand.

## Both sides together

The real Obsidian, the server of `../api` and the plugin in the real KOReader at the same time. It needs Obsidian as above, and KOReader set up in `../kobo/bench`.

```bash
./run.sh both             # every operation on one side, seen on the other, and syncs that are cut off
./run.sh both-random 7    # random operations on both sides with random trouble, with seed 7
```

`both-random` gives every note you make its own mark and keeps a list. At the end each one must be in the vault and on the Kobo, once, unless it was taken away on purpose. During it lines are cut, answers get lost, and both apps are killed in the middle of a sync. When something is wrong it prints everything that happened. The same seed does the same things, though not at the same millisecond.

`SLOT=1` before a command runs it next to another one, with its own vault, screen and port. Three at a time work here. The two halves of `both` are `./run.sh both marks` and `./run.sh both rest`.

## The Kobo and the reading server

The plugin in the real KOReader, paired with the server of `../server`, and for most of them the real Obsidian open on the same vault.

```bash
./run.sh computer-pair       # pairing: what works, and what must not (no Obsidian)
./run.sh computer            # every operation on one side, seen on the other, with syncs that are cut off and a note open in the editor
./run.sh computer-random 7   # random operations on both sides with random trouble, with seed 7
./run.sh computer-html       # the server's HTML next to Obsidian's, for the notes in ../server/test/samples.mjs
```

```bash
KOBO_DRAW=~/projects/kobo-draw ./run.sh drawing   # a drawing on an article, from the Kobo to its highlights in Obsidian
```

`drawing` also loads kobo-draw from that checkout and builds its hub, which needs Go. Read later sends only the highlight; the bench asks kobo-draw to send the drawing. With `main.js`, `manifest.json` and `styles.css` of the [Excalidraw plugin](https://github.com/zsviczian/obsidian-excalidraw-plugin/releases) in `app/obsidian-excalidraw-plugin/`, its screenshots show the drawing too.

`computer-random` keeps a list as `both-random` does. In it answers get lost, the Kobo dies around a request, and the server is killed in the middle of a sync.
