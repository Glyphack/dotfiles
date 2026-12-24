# The reading server: design

One program on the computer with the vault. The Kobo asks it over the Wi-Fi at home. It reads and writes the Markdown files directly, so there is no copy in between that can be old, and nothing waits for Obsidian to open.

## The requests

The same two as the [API](../api/), so the Kobo's sync engine and its store did not change. All over HTTPS, with `Authorization: Bearer <secret of this Kobo>`.

```
GET /inbox
200 { "waiting": [], "articles": [ { "url": "https://example.com/a", "title": "A", "author": "Ann", "site": "Example",
      "note": "about the whole article", "progress": 0.4, "progress_at": "2026-12-01T10:00:00Z",
      "html": "<p>...</p>", "highlights": [ { "text": "lantern", "context": "The sentence around it.", "note": "why" } ] } ] }

POST /messages
[ { "kind": "highlight", "article": "https://example.com/a", "at": "2026-12-01T10:00:00Z",
    "body": { "text": "lantern", "context": "The sentence around it.", "note": "why", "was": "" } } ]
200 { "ok": true }
```

Kinds: `highlight`, `unhighlight`, `article_note`, `progress`, `move` (to `later` or `archive`), `save_link`, `book_highlight`. `was` is the note the Kobo last knew.

Two more for pairing, without a secret: `POST /pair` and `POST /pair/result` (below).

A sync is one `GET /inbox` and one `POST /messages` with the changes of all articles, when there are any. A highlight made with Wi-Fi on is one small `POST /messages` (measured: under 500 bytes). Closing an article with Wi-Fi on sends the position the same way. Turning pages sends nothing.

### Why not "here is everything I have, give me the next state"

From a full state alone the server cannot tell "you removed this highlight on the Kobo" from "this highlight is new on the computer". Something has to remember what both agreed on last time. The Kobo does: its store has, for each article, the highlights and notes as of the last sync. So the Kobo compares, and sends only what changed, each with `was`. It feels the same: one tap, the Kobo says what it did, and gets the Inbox as it is now.

## What each side stores

- **The vault** is the truth: articles, highlights files, `Reading/progress.json`, `Reading/Links.md`, `Clippings`.
- **The server** stores nothing about reading. Outside the vault it keeps its certificate and the list of paired Kobos (`~/.config/read-later`).
- **The Kobo** keeps the EPUBs, KOReader's own highlights, and its store: what was agreed last time and what is not sent yet. Each way of syncing has its own store and folder.

## The rules

| Case | What happens |
|---|---|
| Highlight made on the Kobo | Added to the highlights file. The same one again changes nothing |
| Note changed on one side | That text wins |
| Note changed on both sides | Both texts are kept, in the file and on the Kobo |
| Highlight removed on the Kobo | Removed in the file, unless its note there is one the Kobo never saw: then it stays |
| Highlight removed in Obsidian | Stays on the Kobo until the article leaves it, and is not sent again |
| Finished on the Kobo, or Archive tapped | The note moves to `Reading/Archive` at the next sync |
| Archived or moved on the computer | The article leaves the Kobo at the next sync. Highlights not sent yet are sent first |
| Position | The most recent one wins. A clock that is ahead counts as now. An archived article has none |
| Two notes with the same source | The one in Inbox, then Later, then Archive, the oldest. The others are left alone |
| A request arrives twice, or its answer is lost | The second time changes nothing |
| The Kobo dies after the server took a highlight | At the next sync it sends the highlight again with its note: once in the file |
| The server is killed while it writes | A file is either the old one or the new one, never half. The Kobo sends again |
| One message is bad | The others are applied, the answer is 400 and names it |

The server never deletes or overwrites a note. It moves a note only for something you did on the Kobo.

## TypeScript on Node, not Go

The rules for the highlights file, the links list, file names and the cleaning of the HTML are already written in Dots, in TypeScript. The server is built from those same files (`../../obsidian/src`), so there is one copy of each rule; in Go they would be written a second time and drift apart. Speed is not the limit: an Inbox of 40 articles is answered in well under a second.

## Markdown to HTML without Obsidian

Dots asks Obsidian to render a note. The server uses markdown-it with footnotes, `==marks==`, math left as text, and the same cleaning function as Dots. Compared with the real Obsidian on six made up notes (plain text, code, tables, pictures, callouts and footnotes, other): the text is the same in all six. The HTML is identical in four; with callouts, footnotes and block math the tags around the text differ. The Kobo places highlights by text, so that is enough. An article that the Kobo already has is not built again, as before.

## Writing while Obsidian and iCloud use the files

- A file is written to a hidden temporary file in the same folder, synced to disk, and renamed over the old one. Just before the rename the file is read again: if it changed since (you typed, iCloud brought something), the change is made again on the new text. So what you typed is never lost.
- Requests are handled one after another. Two never work on the same file.
- Obsidian sees the change on disk and shows it in an open editor. Tested with the real Obsidian: text typed in the editor in the same second as a highlight from the Kobo, both end up in the file once.
- **iCloud placeholders.** A file that is not downloaded is `.Name.md.icloud`. The server never concludes "there is no such file" while a placeholder is there: `GET /inbox` and changes to highlights answer 503 until the folder is complete. Otherwise it could make a second highlights file next to the real one.
- **Moving** a note is one rename to a name that is free in the other folder. Obsidian sees a note appear and one disappear. Dots never removes a note by itself.

## If the sync of Dots is also on

The sync in Dots talks to the API and nothing else. It can stay set up: both write to the vault with the same rules, and the same highlight from two ways is one highlight. But an article is then on the Kobo twice, once for each way. Use one way at a time.

Dots is still useful with the reading server: it fetches the pages of links you saved on the Kobo (`Reading/Links.md`) when Obsidian is open.

## The network

- The computer must be awake and on the same Wi-Fi. A sleeping Mac does not answer; the Kobo then says so, keeps everything, and sends at the next sync.
- The Kobo finds the computer with one small UDP message to everybody on the network (port 7323). Some networks do not pass that on (guest networks). Then the address is typed once.
- When the address of the computer changes, the Kobo looks for it again by itself and knows it by its certificate.
- Names like `my-mac.local` are not relied on: a Kobo usually cannot look them up.
- macOS asks once whether Node may accept connections.

## Pairing

As in kobo-draw, over HTTPS:

1. `./start.sh pair` opens pairing for three minutes. Outside that time pairing requests get 403.
2. The Kobo sends `POST /pair { name, nonce }` and remembers the fingerprint (SHA-256) of the certificate it saw. The answer has the server's nonce.
3. The Kobo makes a code of 80 random bits and shows it. You type it on the computer.
4. The Kobo sends `POST /pair/result { nonce, proof }`, only to that certificate, every two seconds. `proof` is HMAC-SHA256 with the code as key over the role, the fingerprint and both nonces.
5. The server checks the typed code against that proof with its own fingerprint. If it fits, it makes a secret of 256 random bits for this Kobo, stores only its SHA-256, and answers with its own proof and the secret. The Kobo checks the proof before it keeps the secret.

Three wrong codes end a try. Three failed tries close pairing. An empty line says no. One Kobo at a time.

I read kobo-draw's code to check that this way really protects against somebody in the middle, and it does: that person must show a certificate of their own, so the Kobo's proof is about another fingerprint and never fits what the computer expects, and without the code they cannot make a proof for either side. The code never travels. Guessing it from a recorded proof needs 2^80 tries.

## How safe is it

**Protected**

- **Somebody on the same Wi-Fi who listens or sits in the middle.** Everything is TLS 1.2 or newer. The Kobo talks only to the certificate it saw at pairing, and there is no setting that turns this off. Plain http is refused. To a wrong certificate the Kobo sends nothing, not even the request line.
- **Somebody who connects to the port.** Every request except pairing needs the secret of a paired Kobo, compared in constant time against the stored hashes. Pairing only answers in the three minutes after you ran `pair`, and needs the code from the Kobo's screen.
- **The rest of the vault and the disk.** The server reads and writes only inside `Reading` and `Clippings`. No request carries a path: articles are found by their source address, and file names are made by the server from titles, cleaned. A link (symlink) in those folders that leads elsewhere is refused.
- **Text from the Kobo** is written as text. It cannot close its highlight and start another, change the properties, leave a code block open, bring HTML, a link that opens a file or another app, or code that a plugin like Dataview runs. The rules are in Dots (`obsidian/src/reading/safe.ts`), which uses them for web pages and for the API too.
- **A bad article.** One that cannot be turned into HTML stays out of the answer and is named in the terminal. The others still go to the Kobo.
- **Floods.** At most 2 MB for a request, 16 connections, 10 seconds for the headers and 30 for a request. The finder answers at most 40 times in 10 seconds, with a small answer.
- **Secrets.** The key, the certificate and the list of Kobos are in `~/.config/read-later`, mode 0600 in a folder of mode 0700, outside the vault and git. The computer stores only a hash of each secret. Logs have the method, the path and the kind of error, never a secret, a code or text.
- **Dependencies.** Security uses only Node's `crypto`, `tls` and `https`. The certificate is made once by the `openssl` of the system. Other packages: `markdown-it` with two plugins, `linkedom` and `yaml`, for the HTML and the properties.

**Not protected**

- **Somebody who can read your files on the computer** has the vault anyway, and the key of the server.
- **Somebody who has the Kobo.** The secret is in KOReader's settings file on the Kobo, which has no file permissions. Until you run `forget` they can do what the Kobo can: read the Inbox, add and remove highlights and notes of the articles in it, move articles to Later or Archive, and add links and book highlights. They cannot remove or change an article, or reach the rest of the vault.
- **Availability.** Somebody on your Wi-Fi can keep the 16 connections busy or use up the three pairing tries. Nothing is read or changed by that; run `pair` again.
- **The passage of a highlight** is kept exactly as it is in the article, so `<` in a passage is not escaped (a note is). Otherwise the highlight would not be found in the article again.
- **The first three minutes** rest on the code: if you type a code that is not the one on your Kobo's screen, you pair somebody else.

## Not tested here

A real Kobo, a real Mac (the firewall question, the `openssl` of macOS, which is LibreSSL), iCloud itself, the iPhone, and UDP on a real Wi-Fi. The tests ran on Linux with OpenSSL 3, the real KOReader and the real Obsidian for Linux.
