# Cobble

One program for each computer that has the vault. The plugin "Read later" on the
Kobo syncs with it on the network at home: it gets the articles in
`Reading/Inbox`, and what you did on the Kobo goes into the notes at once.

    go build                                    # makes cobble
    GOOS=darwin GOARCH=arm64 go build           # for a Mac, from another computer
    ./cobble pair ~/path/to/vault               # the first time
    ./cobble ~/path/to/vault                    # from then on

To pair, tap Read later > Settings > Pair with your computer on the Kobo, and
type the code it shows in the terminal. Without a folder it takes the one in
the variable `vault`. macOS may ask whether Cobble may take connections:
allow it. It uses port 7323 (TCP, and UDP so that the Kobo finds it). When
another Cobble has that port, `cobble` waits and goes on when that one stops.
`cobble pair` does not wait: stop the other one first.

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
  `~/.config/cobble`. Delete `kobos.json` there and no Kobo is paired.
- A note from the Kobo cannot break the highlights file: a line that would end
  its entry or start another one gets a backslash. What is in it otherwise stays
  as you typed it. Dots takes out what Dataview would run in `Reading`.

Tested on Linux with the real KOReader and a made up vault, and used on a Mac
with a real Kobo. Not tested: two Macs that share the vault through iCloud.
