# The reading server

A small program on the computer that has your vault. The Kobo talks to it over the Wi-Fi at home: it gets the articles of `Reading/Inbox`, and what you do on the Kobo is written into the vault at once. Obsidian does not have to be open.

It only works while the computer is awake, on the same Wi-Fi as the Kobo, with the server running.

How it works and how safe it is: [DESIGN.md](DESIGN.md).

**Try it on a copy of your vault first.** It writes into `Reading` and `Clippings` of the vault you give it.

## Start

In this folder:

```
vault=~/path/to/your/vault ./start.sh
```

It prints its address and keeps running. The first time, macOS asks whether Node may accept connections: allow it.

Leave this window open. Stop it with Ctrl+C.

## Install the plugin

Connect the Kobo and run `mise run sync-kobo` in the dotfiles. Eject it and restart KOReader.

## Pair, once

1. On the computer, in a second window: `./start.sh pair`. Pairing is open for three minutes.
2. On the Kobo: **Read later**, Settings, **Sync with**, **Computer**. Then Settings, **Pair with your computer**.
3. The Kobo shows a code of 16 characters. Type it in the window on the computer and press Enter. Spaces and small letters are fine.
4. The Kobo says "Paired with ...". From now on it syncs through the computer.

If the Kobo says that no reading server answered, type the address that the server printed when it started, for example `192.168.1.20:7323`.

You can also run only `./start.sh pair`: when no server runs, it starts one and keeps it running.

## Check

1. Tap **Sync** on the Kobo. The articles of the Inbox are there.
2. Highlight a word, add a note, tap Sync. Open the highlights file of the article in `Reading/Highlights`: both are there.
3. Turn Wi-Fi on while you read and make a highlight: it is in the file a moment later, without Sync.
4. Finish an article and tap Sync: it is in `Reading/Archive`.

## Which Kobos are paired

```
./start.sh kobos
./start.sh forget "Kobo Libra Colour"
```

`forget` takes the name or the id from the list. That Kobo is refused from then on.

## Go back

On the Kobo, choose **API** at **Sync with** for the other way. Each keeps its own articles and settings. Use one at a time, and tap Sync before you change, so nothing waits on the Kobo.

To remove everything of the server from the computer, delete the folder `~/.config/read-later`. Then every Kobo has to pair again.

## When it does not connect

- **"could not be reached"**: is the server running, and the computer awake? Are both on the same Wi-Fi (not a guest network)?
- **The firewall**: System Settings, Network, Firewall, Options: `node` must be allowed.
- **The address changed**: the Kobo looks for the computer by itself. If it does not find it, type the new address at Settings, **Address of the server**, like `https://192.168.1.20:7323`.
- **"does not know this e-reader"**: pair again.
- **"is not the one this e-reader is paired with"**: another computer answers at that address, or `~/.config/read-later` was deleted. Nothing was sent. Pair again if it is your computer.
- **"is still in iCloud"** (503): the vault is not fully downloaded on this computer. Open the folder in Finder and wait.
- **Port 7323 is taken**: start with `PORT=7400 ./start.sh`, and type the address with that port on the Kobo.

## For development

`npm install`, then `npm test` builds `reading-server.mjs` from `src/` and runs the tests. The built file is in git, so running needs only Node.
