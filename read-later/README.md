# Read later

Save links with [Obsidian Web Clipper](https://obsidian.md/clipper) into Obsidian, and read and highlight them there or on a Kobo.

Articles are notes in the vault: `Reading/Inbox` is what I am reading now, `Reading/Later` is saved, `Reading/Archive` is done. Highlights go to `Reading/Highlights`. The format is in [Dots](../obsidian/README.md#reading), the Obsidian plugin.

A KOReader plugin, [readlater.koplugin](../kobo/readlater.koplugin), syncs with a program on the Mac, [Cobble](server/README.md). It gives the Kobo the Inbox from the files in the vault, and writes the highlights, notes, positions, moves and saved links of the Kobo into them. They are there right after the sync.

The program has to run, and the Mac has to be awake and on the same Wi-Fi as the Kobo. With several Macs any one of them will do. Obsidian does not need to be open.

## Install

On the Mac, with the Kobo connected:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/read-later/install.sh)"
```

It installs Dots in the vault, the plugin on the Kobo and the program in `~/.local/bin`. It needs Node and Go. Run it again to update. It says at the end what is left to do.

To try a branch, take the script from that branch and name it at the end: `-- <owner/repo> <branch>`.

Pair the Kobo once with each Mac: run `pkill cobble; cobble pair "$vault"` on the Mac, choose pair in the Read later menu on the Kobo, and type the code it shows into the terminal. The Kobo then finds whichever Mac is there.

[Hammerspoon](../hammerspoon2/cobble.ts) keeps Cobble running. When it stops, a notification says so and it is started again; what it prints is in the Hammerspoon console. After pairing, stop the one in the terminal with Ctrl+C, and the one of Hammerspoon goes on. Without Hammerspoon, run `cobble "$vault"`.

## Test

[e2e/run.sh](e2e/run.sh) sends an article to a real KOReader, highlights it there, adds a note, and checks that both arrive in the vault.
