# read-later

One program for each computer that has the vault. The plugin "Read later" on the
Kobo syncs with it on the network at home: it gets the articles in
`Reading/Inbox`, and what you did on the Kobo goes into the notes at once.

    go build                                    # makes read-later
    GOOS=darwin GOARCH=arm64 go build           # for a Mac, from another computer
    ./read-later pair ~/path/to/vault           # the first time
    ./read-later ~/path/to/vault                # from then on

To pair, tap Read later > Settings > Pair with your computer on the Kobo, and
type the code it shows in the terminal. Without a folder it takes the one in
the variable `vault`. macOS may ask whether read-later may take connections:
allow it. It uses port 7323 (TCP, and UDP so that the Kobo finds it).

Pair once with each computer. The Kobo then finds whichever is there, at any
address. With Wi-Fi on it sends what you did soon after, and before it sleeps.
What cannot go waits on the Kobo. When two computers share the vault through
iCloud, give iCloud time before you sync with the other one: until then the Kobo
gets the older files back from it.

It reads and writes only `Reading` and `Clippings`: highlights and notes in
`Reading/Highlights`, positions in `Reading/progress.json`, saved links in
`Reading/Links.md`, highlights of your own books in `Clippings`. It moves an
article to Later or Archive when you do that on the Kobo. It never deletes a
note. When iCloud has not downloaded a file it changes nothing and says so.

- Always TLS. The Kobo keeps the certificate at pairing and talks to no other.
- Pairing is open for three minutes after `pair`, for one Kobo. The code proves
  to both sides that nobody is in between, and never travels.
- Each Kobo has a secret of its own. Only its SHA-256 is on the computer, in
  `~/.config/read-later`. Delete `kobos.json` there and no Kobo is paired.
- Text from the Kobo is written so that nothing in it runs in Obsidian.

Tested on Linux with the real KOReader and a made up vault. Not tested: a Mac,
a real Kobo, iCloud.
