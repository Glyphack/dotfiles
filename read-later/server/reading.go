package main

// What the Kobo asks and tells, on the notes of the vault. The formats are those
// of Dots (obsidian/README.md, Reading).

import (
	"bytes"
	"cmp"
	"encoding/json"
	"math"
	"slices"
	"strings"
	"time"
)

const (
	inboxFolder      = "Reading/Inbox"
	laterFolder      = "Reading/Later"
	archiveFolder    = "Reading/Archive"
	highlightsFolder = "Reading/Highlights"
	booksFolder      = "Clippings"
	linksFile        = "Reading/Links.md"
	progressFile     = "Reading/progress.json"
)

type reading struct {
	files *files
}

// An article of the Inbox, as the Kobo gets it.
type article struct {
	URL        string      `json:"url"`
	Title      string      `json:"title"`
	Author     string      `json:"author"`
	Site       string      `json:"site"`
	Note       string      `json:"note"`
	Highlights []highlight `json:"highlights"`
	Progress   float64     `json:"progress"`
	ProgressAt string      `json:"progress_at"`
	HTML       string      `json:"html"`
}

// Something the Kobo did.
type message struct {
	Kind string `json:"kind"`
	// The address of the article, or empty.
	Article string         `json:"article"`
	Body    map[string]any `json:"body"`
	At      string         `json:"at"`
}

// text is empty when the message does not have it.
func (m message) text(name string) string {
	text, _ := m.Body[name].(string)
	return text
}

// badMessage is a change that cannot be used. The Kobo keeps it and shows it.
type badMessage string

func (b badMessage) Error() string { return string(b) }

func missing(name string) error {
	return badMessage("There is no good " + name + " in it.")
}

// For the Kobo

// inbox is everything the Kobo needs to know about the articles you are reading, except videos.
func (r reading) inbox() ([]article, error) {
	notes, err := r.files.notes(inboxFolder)
	if err != nil {
		return nil, err
	}
	marks, err := r.files.notes(highlightsFolder)
	if err != nil {
		return nil, err
	}
	progress, err := r.files.read(progressFile)
	if err != nil {
		return nil, err
	}
	positions := parsePositions(progress)
	articles := []article{}
	for _, n := range notes {
		url := n.address("source")
		if url == "" || isYouTube(url) || slices.ContainsFunc(articles, func(a article) bool { return a.URL == url }) {
			continue
		}
		text, err := r.files.read(n.path)
		if err != nil {
			return nil, err
		}
		html := htmlOf(text[len(frontMatter.FindString(text)):])
		if html == "" {
			continue
		}
		a := article{URL: url, Title: cmp.Or(n.property("title"), n.name), Author: n.property("author"), Site: n.property("site"),
			Highlights: []highlight{}, HTML: html}
		if file := find(marks, "highlights_of", url); file != nil {
			text, err := r.files.read(file.path)
			if err != nil {
				return nil, err
			}
			known := parseHighlights(text)
			a.Note = known.note
			for _, e := range known.entries {
				a.Highlights = append(a.Highlights, e.highlight)
			}
		}
		a.Progress, a.ProgressAt = positions[url].Progress, positions[url].At
		articles = append(articles, a)
	}
	slices.SortFunc(articles, func(a, b article) int { return strings.Compare(a.URL, b.URL) })
	return articles, nil
}

// find is the first of the notes with this web address as a property.
func find(notes []note, property, url string) *note {
	for i, n := range notes {
		if n.address(property) == url {
			return &notes[i]
		}
	}
	return nil
}

// article is the note of an article and the folder it is in, nil when there is
// none. With more than one: the one you are reading, else the one to read.
func (r reading) article(url string) (*note, string, error) {
	for _, folder := range []string{inboxFolder, laterFolder, archiveFolder} {
		notes, err := r.files.notes(folder)
		if err != nil {
			return nil, "", err
		}
		if n := find(notes, "source", url); n != nil {
			return n, folder, nil
		}
	}
	return nil, "", nil
}

// From the Kobo

// applyAll writes what the Kobo did into the files. Doing the same a second time
// changes nothing. One that cannot be used does not stop the others.
func (r reading) applyAll(messages []message) error {
	var bad error
	for _, m := range messages {
		err := r.apply(m)
		if _, ok := err.(badMessage); ok {
			bad = err
		} else if err != nil {
			return err
		}
	}
	return bad
}

func (r reading) apply(m message) error {
	m.makeSafe()
	url, was := cleanURL(m.Article), m.text("was")
	h := highlight{Text: trim(m.text("text")), Context: m.text("context"), Note: m.text("note")}
	if h.Text == "" && strings.HasSuffix(m.Kind, "highlight") {
		return missing("text")
	}
	switch m.Kind {
	case "highlight":
		return r.changeHighlights(url, func(file string) string { return addHighlight(file, h, was, findEntry) })
	case "unhighlight":
		return r.changeHighlights(url, func(file string) string { return removeHighlight(file, h, was) })
	case "article_note":
		return r.changeHighlights(url, func(file string) string { return setArticleNote(file, m.text("text"), was) })
	case "progress":
		// A value that is no position would wipe the others out of the file.
		value, ok := m.Body["value"].(float64)
		if !ok || value < 0 || value > 1 {
			return missing("value")
		}
		return r.setProgress(url, value, m.At)
	case "move":
		switch m.text("to") {
		case "later":
			return r.move(url, laterFolder)
		case "archive":
			return r.move(url, archiveFolder)
		}
		return missing("to")
	case "save_link":
		link := urlInText.FindString(m.text("url"))
		if hostOf(link) == "" {
			return missing("url")
		}
		return r.saveLink(link)
	case "book_highlight":
		// The Kobo is the only one that writes there, and always the same way.
		return r.highlightBook(m, func(file string) string { return addHighlight(file, h, was, findExactEntry) })
	}
	return badMessage("This kind of change is not known.")
}

func (r reading) changeHighlights(url string, change func(string) string) error {
	notes, err := r.files.notes(highlightsFolder)
	if err != nil {
		return err
	}
	if file := find(notes, "highlights_of", url); file != nil {
		return r.files.edit(file.path, change)
	}
	n, _, err := r.article(url)
	if err != nil {
		return err
	}
	name, properties := fileNameOf(hostOf(url)), "highlights_of: "+jsonOf(url)
	if n != nil {
		name = n.name
		properties += "\narticle: " + jsonOf("[["+name+"]]")
	}
	return r.newFile(highlightsFolder, name+"-highlights", properties, change)
}

func (r reading) highlightBook(m message, change func(string) string) error {
	file, title := m.text("file"), m.text("title")
	notes, err := r.files.notes(booksFolder)
	if err != nil {
		return err
	}
	for _, n := range notes {
		if n.properties["file"].Value == file {
			return r.files.edit(n.path, change)
		}
	}
	properties := "book: " + jsonOf(title) + "\nauthor: " + jsonOf(m.text("author")) + "\nfile: " + jsonOf(file)
	return r.newFile(booksFolder, fileNameOf(cmp.Or(title, file)), properties, change)
}

// newFile makes a highlights file, when the change puts something in it.
func (r reading) newFile(folder, name, properties string, change func(string) string) error {
	empty := newHighlightsFile(properties)
	return r.files.edit(r.files.freePath(folder, name), func(text string) string {
		// There is a text when somebody made the file in this very moment.
		if after := change(cmp.Or(text, empty)); after != empty {
			return after
		}
		return text
	})
}

func (r reading) move(url, folder string) error {
	n, from, err := r.article(url)
	if err != nil {
		return err
	}
	if n != nil && from != folder {
		if err := r.files.move(*n, folder); err != nil {
			return err
		}
	}
	if folder != archiveFolder {
		return nil
	}
	return r.changePositions(func(positions map[string]position) { delete(positions, url) })
}

// saveLink puts a link on the list. Dots fetches the page when Obsidian is open.
// Saving an article again brings it back from the archive.
func (r reading) saveLink(url string) error {
	n, folder, err := r.article(cleanURL(url))
	switch {
	case err != nil:
		return err
	case n == nil:
		return r.files.edit(linksFile, func(list string) string { return addLink(list, url) })
	case folder == archiveFolder:
		return r.files.move(*n, laterFolder)
	}
	return nil
}

// Positions

type position struct {
	// From 0 to 1.
	Progress float64 `json:"progress"`
	At       string  `json:"at"`
}

// setProgress: the most recent position wins. An archived article has none.
func (r reading) setProgress(url string, progress float64, at string) error {
	when, err := time.Parse(time.RFC3339, at)
	if err != nil {
		return missing("at")
	}
	_, folder, err := r.article(url)
	if err != nil || folder == archiveFolder {
		return err
	}
	if now := time.Now(); when.After(now) {
		// A clock that is ahead would win from every later position.
		when = now
	}
	next := position{math.Round(progress*10000) / 10000, when.UTC().Format("2006-01-02T15:04:05.000Z")}
	return r.changePositions(func(positions map[string]position) {
		if next.At > positions[url].At {
			positions[url] = next
		}
	})
}

func (r reading) changePositions(change func(map[string]position)) error {
	return r.files.edit(progressFile, func(text string) string {
		positions := parsePositions(text)
		change(positions)
		var out bytes.Buffer
		json.Indent(&out, []byte(jsonOf(positions)), "", "\t")
		return out.String() + "\n"
	})
}

// parsePositions: a broken file starts again, only the positions are lost.
func parsePositions(text string) map[string]position {
	positions := map[string]position{}
	json.Unmarshal([]byte(text), &positions)
	return positions
}

// jsonOf is as JavaScript writes it, with & and < as they are.
func jsonOf(value any) string {
	var out strings.Builder
	encoder := json.NewEncoder(&out)
	encoder.SetEscapeHTML(false)
	encoder.Encode(value)
	return strings.TrimSuffix(out.String(), "\n")
}
