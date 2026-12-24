package main

// What the Kobo asks and tells, on the notes of the vault. The formats are those
// of Dots (obsidian/README.md, Reading).

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log"
	"math"
	"slices"
	"strconv"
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
	return badMessage(fmt.Sprintf("There is no good %q in it.", name))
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
		html, err := htmlOf(text[len(frontMatter.FindString(text)):])
		if err != nil {
			// The Kobo gets the others.
			log.Printf("%s does not go to the Kobo: %v", n.path, err)
		}
		if html == "" {
			continue
		}
		a := article{URL: url, Title: n.property("title"), Author: n.property("author"), Site: n.property("site"),
			Highlights: []highlight{}, HTML: html}
		if a.Title == "" {
			a.Title = n.name
		}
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
		if i := indexOf(positions, url); i != -1 {
			a.Progress, a.ProgressAt = positions[i].Progress, positions[i].At
		}
		articles = append(articles, a)
	}
	slices.SortFunc(articles, func(a, b article) int { return strings.Compare(a.URL, b.URL) })
	return articles, nil
}

// find is the oldest of the notes with this web address as a property.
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
	for _, m := range messages {
		m.makeSafe()
	}
	var bad []string
	for _, joined := range joinMessages(messages) {
		err := r.apply(joined)
		if why, ok := err.(badMessage); ok {
			bad = append(bad, string(why))
		} else if err != nil {
			return err
		}
	}
	if bad != nil {
		return badMessage(strings.Join(bad, " "))
	}
	return nil
}

// joinMessages puts the messages about one thing together, the oldest first. The
// last one says how it is now. Applied one by one a second time, an older note
// would look like something new.
func joinMessages(messages []message) [][]message {
	var groups [][]message
	places := map[string]int{}
	for i, m := range messages {
		thing := strconv.Itoa(i)
		switch m.Kind {
		case "highlight", "unhighlight", "book_highlight":
			thing = strings.Join([]string{"highlight", m.Article, m.text("file"), comparable(m.text("text")), letters(m.text("context"))}, "\x00")
		case "article_note":
			thing = "note\x00" + m.Article
		}
		place, ok := places[thing]
		if !ok {
			place = len(groups)
			places[thing] = place
			groups = append(groups, nil)
		}
		groups[place] = append(groups[place], m)
	}
	return groups
}

// apply does what the last of these messages about one thing says.
func (r reading) apply(joined []message) error {
	m := joined[len(joined)-1]
	// The notes in these messages, and the ones they replaced.
	var known []string
	for _, each := range joined {
		known = append(known, each.text("was"), each.text("note"))
		if each.Kind == "article_note" {
			known = append(known, each.text("text"))
		}
	}
	h := highlight{Text: trim(m.text("text")), Context: m.text("context"), Note: m.text("note")}
	switch m.Kind {
	case "highlight", "unhighlight", "article_note", "progress", "move":
		if hostOf(m.Article) == "" {
			return missing("article")
		}
	}
	switch m.Kind {
	case "highlight", "unhighlight", "book_highlight":
		if h.Text == "" {
			return missing("text")
		}
	}
	url := cleanURL(m.Article)
	switch m.Kind {
	case "highlight":
		return r.changeHighlights(url, func(file string) string { return addHighlight(file, h, known, findEntry) })
	case "unhighlight":
		return r.changeHighlights(url, func(file string) string { return removeHighlight(file, h, known) })
	case "article_note":
		return r.changeHighlights(url, func(file string) string { return setArticleNote(file, m.text("text"), known) })
	case "progress":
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
		urls := urlsIn(m.text("url"))
		if urls == nil {
			return missing("url")
		}
		return r.saveLink(urls[0])
	case "book_highlight":
		if m.text("file") == "" {
			return missing("file")
		}
		return r.highlightBook(m.text("file"), m.text("title"), m.text("author"), h, known)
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

func (r reading) highlightBook(file, title, author string, h highlight, known []string) error {
	// The Kobo is the only one that writes here, and always the same way.
	change := func(text string) string { return addHighlight(text, h, known, findExactEntry) }
	notes, err := r.files.notes(booksFolder)
	if err != nil {
		return err
	}
	for _, n := range notes {
		if n.properties["file"].Value == file {
			return r.files.edit(n.path, change)
		}
	}
	name := title
	if name == "" {
		name = file
	}
	properties := "book: " + jsonOf(title) + "\nauthor: " + jsonOf(author) + "\nfile: " + jsonOf(file)
	return r.newFile(booksFolder, fileNameOf(name), properties, change)
}

// newFile makes a highlights file, when the change puts something in it.
func (r reading) newFile(folder, name, properties string, change func(string) string) error {
	empty := newHighlightsFile(properties)
	return r.files.edit(r.files.freePath(folder, name), func(text string) string {
		if text != "" {
			// Somebody made it in this very moment.
			return change(text)
		}
		if text := change(empty); text != empty {
			return text
		}
		return ""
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
	return r.changePositions(func(positions []position) []position {
		return slices.DeleteFunc(positions, func(p position) bool { return p.url == url })
	})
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
	url string
	// From 0 to 1.
	Progress float64 `json:"progress"`
	At       string  `json:"at"`
}

func indexOf(positions []position, url string) int {
	return slices.IndexFunc(positions, func(p position) bool { return p.url == url })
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
	return r.changePositions(func(positions []position) []position {
		next := position{url, math.Round(progress*10000) / 10000, when.UTC().Format("2006-01-02T15:04:05.000Z")}
		i := indexOf(positions, url)
		if i == -1 {
			return append(positions, next)
		}
		if next.At > positions[i].At {
			positions[i] = next
		}
		return positions
	})
}

func (r reading) changePositions(change func([]position) []position) error {
	return r.files.edit(progressFile, func(text string) string {
		positions := parsePositions(text)
		before := positionsText(positions)
		if after := positionsText(change(positions)); after != before {
			return after
		}
		return text
	})
}

// parsePositions reads them in the order of the file. A broken file starts
// again: only the positions are lost.
func parsePositions(text string) []position {
	var positions []position
	decoder := json.NewDecoder(strings.NewReader(text))
	if start, _ := decoder.Token(); start != json.Delim('{') {
		return nil
	}
	for decoder.More() {
		url, _ := decoder.Token()
		var p position
		if decoder.Decode(&p) != nil {
			break
		}
		p.url, _ = url.(string)
		positions = append(positions, p)
	}
	return positions
}

// positionsText is as Dots writes it.
func positionsText(positions []position) string {
	if len(positions) == 0 {
		return "{}\n"
	}
	var out bytes.Buffer
	for i, p := range positions {
		start := ","
		if i == 0 {
			start = "{"
		}
		out.WriteString(start + jsonOf(p.url) + ":" + jsonOf(p))
	}
	out.WriteString("}")
	var text bytes.Buffer
	json.Indent(&text, out.Bytes(), "", "\t")
	return text.String() + "\n"
}

// jsonOf is as JavaScript writes it, with & and < as they are.
func jsonOf(value any) string {
	var out strings.Builder
	encoder := json.NewEncoder(&out)
	encoder.SetEscapeHTML(false)
	encoder.Encode(value)
	return strings.TrimSuffix(out.String(), "\n")
}
