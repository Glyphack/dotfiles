# Read later

Save links with [Obsidian Web Clipper](https://obsidian.md/clipper) into Obsidian, and read and highlight them there or on a Kobo.

Articles are notes in the vault: `Reading/Inbox` is what I am reading now, `Reading/Later` is saved, `Reading/Archive` is done. Highlights go to `Reading/Highlights`. The format is in [Dots](../obsidian/README.md#reading), the Obsidian plugin.

A KOReader plugin, [readlater.koplugin](../kobo/readlater.koplugin), fetches the Inbox and sends highlights, notes and the position back. It can fetch from:

- the computer that has the vault, over the Wi-Fi at home: [server/](server/)
- an API, from anywhere: [api/](api/)

A Sync asks for the whole Inbox in one request, and sends what changed in all articles in one other. The Kobo shows one message meanwhile and says at the end what was done. Tap the message to stop.

## Install

On the Mac, with the Kobo connected:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/read-later/install.sh)"
```

It installs Dots in the vault, the plugin on the Kobo and the API on your Cloudflare account. It needs Node, and asks you to log in to Cloudflare the first time. Run it again to update. It says at the end what is left to do.

To try a branch, take the script from that branch and name it at the end: `-- <owner/repo> <branch>`.

Nothing here starts or deploys by itself.
