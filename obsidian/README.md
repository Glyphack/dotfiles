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

## Reading

A reading list for articles, in the vault. An article is a note with the address of the page as `source`:

- `Reading/Later`: saved to read some day.
- `Reading/Inbox`: reading now.
- `Reading/Archive`: done.

Everything is made the first time the plugin runs. `Reading/Reading.base` shows the three lists with their pictures. Delete it to get a new one.

To save the page you are on, import the files in `clipper/` as templates in Web Clipper.
To save only a link, use `Read later` in the menu of a link, share it with Obsidian on the phone, or write it in `Reading/Links.md`.
Dots downloads the article and then removes the link.
A page that only works with JavaScript has to wait for the Mac.
A link that does not work at all stays in the list with `clip by hand` behind it.

Move an article with the commands `Read now`, `Move to Later` and `Archive`, or drag the file. Add the commands to the mobile toolbar for the phone.

Tracking is removed from the `source` by itself. When you clip a page twice you have two notes with the same highlights. Dots removes nothing by itself. The command `Tidy reading` shows which notes are double and which one stays, and moves the others to the trash after you confirm.

An article opens in reading mode, where you stopped. Other notes keep the mode they had.

Select text in an article to get three buttons:

- `Highlight`: save the passage.
- `Add note`: save it with a note.
- `Save word`: add the word to `Reading/Words.md`.

The article itself is never changed. Highlights are in `Reading/Highlights/<article>-highlights.md`, and the article is colored from that file:

```
---
highlights_of: "https://example.com/article"
article: "[[Article]]"
---

A note about the whole article.

***

> The passage.

Context: The sentence around it, when the passage is only a part of one.

A note about the passage.

***
```

Edit it like any other note. Remove an entry to remove the highlight.
The icon after a passage opens its entry, and `Show in article` goes back.

### Kobo

`Reading/Inbox` can be on a Kobo too, see [read-later](../read-later/README.md). With the API: set the address of the server and its token in Dots settings. The token is in Obsidian's secret storage, which does not sync, so set it on each device. Without both nothing is synced.

It syncs when you open Obsidian or come back to it, and with the command `Sync reading`. When you leave or quit Obsidian it sends the Inbox if that changed. Nothing is sent while you read. The server takes 1.9 MB: when the Inbox is larger, the largest articles stay out.
Articles in the Inbox go to the Kobo with their highlights, notes and position. Videos and articles over 1.9 MB do not.

What you do on the Kobo comes back:

- Highlights and notes are added to the highlights file. A note that you changed on both sides keeps both texts.
- Highlights in books go to `Clippings/<book>.md`.
- The position, moving to Later or Archive, and saved links work like in Obsidian.

Something from the Kobo that cannot be applied is kept in `Reading/Sync problems.md`.
You only hear about a sync when it fails, once.

### Drawings

Drawings come from [kobo-draw](https://github.com/glyphack-morph/kobo-draw), an app for the pen on the Kobo with its own program on the Mac. Let that program write in the vault, for example in `excalidraw/`, and draw on an article: select text, `Draw note`.

There is one drawing for each article or book. Dots puts it at the top of the highlights file, and the article has a button that opens it. kobo-draw sends the drawings itself, with its `Sync notes` or its option to send when the Kobo goes to sleep, and a drawing you change on the Kobo changes here. A highlight with a drawing comes with Read later's `Sync` like any other, with the note kobo-draw gave it. To see it as a drawing you need the Excalidraw plugin.

A drawing is found by its title, so two articles with the same title show the same drawings. Take the drawing out of the highlights and it stays out until it changes again.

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

## Install

Set `vault` to the folder of your vault, build and copy the plugin, then turn on Dots in the community plugins:

```bash
vault=~/my-vault npm run install-vault
```

The phone gets the plugin with the vault, when the sync includes the `.obsidian` folder.

`npm test` runs the tests. `npm run test:pages` also downloads the pages in `test/pages.txt` and makes notes of them.

## Todo

- Remove all traces of `sync-manifest.json`, the old record of published notes. The plugin still deletes a leftover one from the vault config folder on startup.

## Keep Text in the Middle

This feature mimics the `scrolloff=999` setting in vim.
Turn it on with the `Typewriter mode` toggle in Dots settings, or run the `Toggle typewriter mode` command.

## Zen Mode

Close everything and just see your current note
