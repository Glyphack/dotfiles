# Dots

Opinionated dotfile style obsidian customizations.

This repo is generated from obsidian plugin template and is vibe coded. The features are simple enough to verify it works.

## Weekly Note

Created from a template in `Templates/Weekly Note Template.md`.
Placed into `Weekly/yyyy-ww.md` where `ww` is the week number.
First day of the week is Monday.

## Daily Note

Automatically creates daily note when you open Obsidian.
On mobile where typing a date is hard this makes it easier.
Whenever you want to link to current date you can just type `[[202...]]` and link it easily.

## Log

Run the `Log` command to open a modal and write a timestamped line into the current weekly note.
The line goes under a header for the current day, creating the header if it is missing.

The modal has these fields:

- Message: what happened. Required.
- Place: an optional location tag.
- From: an optional start time like `09:30` or `0930`. When set the line shows a start and end range.

## Track time

Run the `Track time` command to start a focus session and log it to the weekly note.
It writes the same kind of timestamped line as `Log`, tagged with `#focus-session` and the goal.

On desktop it also starts a countdown in the menu bar with Hammerspoon 2, and sets the goal in One Thing.

Pausing, resuming or stopping the countdown updates the log:

```
14:00-14:11 > #focus-session Programming: fix auth bug
14:11-14:20 > Pause
14:20-14:34 > #focus-session Programming: fix auth bug
```

A pause is its own line, and a resume starts a new focus line.
A session that is stopped early ends at the time it was stopped, with `(stopped early, planned 25 min)` after it.
The planned time is the length of the whole session.

If the ntfy topic is set then it will also send a push notification when the session ends.
Pausing or stopping the session cancels it.
Useful to create a reminder when I'm on the phone and track time with the same action.

## Links

Scripts outside Obsidian use these links. They only pass the arguments and the plugin does the rest.

- `obsidian://dots-log?message=...&place=...&from=...` works like `Log`.
- `obsidian://dots-track-time?category=...&duration=...&message=...` works like `Track time`.
- `obsidian://dots-continue-focus` starts the last focus session of today again, or resumes it when it is paused.
- `obsidian://dots-pause-focus`, `obsidian://dots-resume-focus` and `obsidian://dots-stop-focus` are opened by the countdown to update the log.
- `obsidian://dots-read-later?url=...` works like `Read later`, see Reading.

Add `background=1` to hide Obsidian again when it is done.

## Sync to Blog

I build my blog using a static site generator.
To emulate obsidian publish I am exporting notes from obsidian to my blog repository.
The site generator picks up the notes and generates pages for them.

You need to set your blog `content` directory in settings.
It can start with `~` or `$HOME`, so the same setting works on machines with different usernames.
This means the blog must be on the same machine. So publishing from mobile is no possible.

Front matter keys:

- `share: true`: publish this note.
- `dest`: the folder inside `content` where the note goes. It is used as is. `blog/my-post` ends up in `content/blog/my-post` and `my-note` ends up in `content/my-note`.

hugo keys are also supported:

- `url` to specify what URL to use.
- `layout` to customize how the page will render.

Run `publish-notes` command and the notes are copied to blog folder.
Turn on auto publish in settings and you don't have to run the command at all.

A `.dots-synced` is created after publish to keep track what was created.
Keep it with the blog, it is how an unpublished note gets removed later.

The path is checked before anything is written, so a wrong path gives you one clear message instead of one failure per note.

Handling images is tricky.
To make it simpler I bundle a note and all of it's attachments into one folder.
So a `my-post.md` becomes `my-post/index.md` and attachments can be inside the folder.

Note links are transformed so they work on the blog too, here are the rules:

- A wiki link that starts with `[[` or `![[` is always transformed.
- A markdown link is transformed only when it resolves to a note or a file in the vault. Anything else, like a web address or a `#heading` link, is kept as is.
- A link that resolves to a note gets its address this way.
  - If the other note is published the link is constructed based on the `dest` so on the website the link works.
  - If the other note is not published and has no `source` then the link becomes normal text.
  - If the other note is not published bu has a `source` then the link is the source.
- The text for the link is either the text or the alias text. `[[text|alias]]` shows alias but `[[text]]` shows text. `[text](note.md)` shows text.
- `[[other-note#heading]]` links will end up as `(other-note)[/path/to/note]` so the heading information is dropped.
- Attachments live next to not so `![a chart](attachments/chart.png)` becomes `![a chart](chart.png)`
- A link to a file that is not a note copies the file next to the note too. `[[feeds.opml|this OPML file]]` becomes `[this OPML file](feeds.opml)`.
- The front matter links are untouched and just unwrapped.

Dataview blocks are removed before publishing.

### Favorites

Articles in `Reading` with the tag `favorite` are written to `data/favorites.json` in the blog, next to the `content` folder.
Each one has a `title`, a `url` and `authors`, and the newest `created` comes first.
The file is updated each time notes are published, so with auto publish on you only have to add the tag.

### Image metadata

Publishing needs `exiftool` installed (`brew install exiftool`).

This is for removing exif metadata like location from the image before publishing.

Two commands clean images without publishing:

- `Remove EXIF data`: cleans the images embedded in the current note.
- `Remove EXIF data from all files`: checks every file in the vault and cleans all images.

## Post to X

Run the `Post to X` command to send the selection, or the note without its front matter, to Typefully.
Typefully makes a draft for X. Review it there and post it.
Set the Typefully API key in Dots settings first. It is kept in Obsidian's secret storage.

## Reading

I save my reading list to obsidian using obsidian web clipper.

## Voice typing

Speak and the text goes into the note.
It works on the phone and on the computer, without internet and without another app.
The sound stays on the device.

Download a language in Dots settings first: English, Farsi or Dutch.
Every device needs its own download, because the files are not in the vault.

Run the `Voice typing` command and speak.
On the phone, add it to the buttons above the keyboard: Settings, Interface, Editor toolbar, Add a command.
A bar shows the text while you speak. Press the check mark to put the text at the cursor, or the cross to drop it.
Running the command again also puts the text in the note.

- With `Auto detect` the plugin finds out which of the downloaded languages you speak. Speak one language in each recording.
- On the phone, opening another app ends the recording and keeps the text.

The speech recognition is [TinyASR](https://github.com/dkaraush/tinyasr), which has the Apache 2.0 license.
`src/voice/tinyasr.wasm.gz` is TinyASR built for the browser with one small fix, and `src/voice/build-tinyasr.sh` builds it again.

## Keep Text in the Middle

This feature mimics the `scrolloff=999` setting in vim.
Turn it on with the `Typewriter mode` toggle in Dots settings, or run the `Toggle typewriter mode` command.

## Zen Mode

Close everything and just see your current note

## Install

Set `vault` to the folder of your vault, build and copy the plugin, then turn on Dots in the community plugins:

```bash
vault=~/my-vault npm run install-vault
```

The phone gets the plugin with the vault, when the sync includes the `.obsidian` folder.
