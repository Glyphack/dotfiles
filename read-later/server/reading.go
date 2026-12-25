package main

// What the Kobo asks and tells, on the notes of the vault. The formats are those
// of Dots (obsidian/README.md, Reading).

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"math"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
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
	Kind string
	// The address of the article, or empty.
	Article string
	At      string
	// Each kind has only some of these.
	Body struct {
		Text, Context, Note string
		// The note the Kobo knew before this one.
		Was string
		// Of a book.
		File, Title, Author string
		// Where the article goes.
		To string
		// A link to save.
		URL string
		// A position.
		Value *float64
	}
}

// badMessage is a change that cannot be used. The Kobo keeps it and shows it.
type badMessage string

func (b badMessage) Error() string { return string(b) }

func missing(name string) error {
	return badMessage("There is no good " + name + " in it.")
}

// For the Kobo

// inbox is everything the Kobo needs to know about the articles you are reading, except videos.
func (v *vault) inbox() ([]article, error) {
	notes, err := v.notes(inboxFolder)
	if err != nil {
		return nil, err
	}
	marks, err := v.notes(highlightsFolder)
	if err != nil {
		return nil, err
	}
	progress, err := v.read(progressFile)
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
		text, err := v.read(n.path)
		if err != nil {
			return nil, err
		}
		html := htmlOf(text[len(frontMatter.FindString(text)):])
		if html == "" {
			continue
		}
		a := article{URL: url, Title: cmp.Or(n.property("title"), n.name), Author: n.property("author"), Site: n.property("site"),
			Highlights: []highlight{}, Progress: positions[url].Progress, ProgressAt: positions[url].At, HTML: html}
		if file := find(marks, "highlights_of", url); file != nil {
			text, err := v.read(file.path)
			if err != nil {
				return nil, err
			}
			known := parseHighlights(text)
			a.Note = known.note
			for _, e := range known.entries {
				a.Highlights = append(a.Highlights, e.highlight)
			}
		}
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
func (v *vault) article(url string) (*note, string, error) {
	for _, folder := range []string{inboxFolder, laterFolder, archiveFolder} {
		notes, err := v.notes(folder)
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
func (v *vault) applyAll(messages []message) error {
	var bad error
	for _, m := range messages {
		err := v.apply(m)
		if _, ok := err.(badMessage); ok {
			bad = err
		} else if err != nil {
			return err
		}
	}
	return bad
}

func (v *vault) apply(m message) error {
	url, body := cleanURL(m.Article), m.Body
	h := highlight{Text: body.Text, Context: body.Context, Note: body.Note}
	// It is compared with the note in the file, which was cleaned.
	was := cleanNote(body.Was)
	if strings.HasSuffix(m.Kind, "highlight") && strings.TrimSpace(h.Text) == "" {
		return missing("text")
	}
	switch m.Kind {
	case "highlight":
		return v.changeHighlights(url, func(file string) string { return addHighlight(file, h, was, false) })
	case "unhighlight":
		return v.changeHighlights(url, func(file string) string { return removeHighlight(file, h, was) })
	case "article_note":
		return v.changeHighlights(url, func(file string) string { return setArticleNote(file, body.Text, was) })
	case "book_highlight":
		// The Kobo is the only one that writes there, and always the same way.
		return v.highlightBook(m, func(file string) string { return addHighlight(file, h, was, true) })
	case "progress":
		// A value that is no position would wipe the others out of the file.
		if body.Value == nil || *body.Value < 0 || *body.Value > 1 {
			return missing("value")
		}
		return v.setProgress(url, *body.Value, m.At)
	case "move":
		folder := map[string]string{"later": laterFolder, "archive": archiveFolder}[body.To]
		if folder == "" {
			return missing("to")
		}
		return v.moveArticle(url, folder)
	case "save_link":
		link := urlInText.FindString(body.URL)
		if link == "" {
			return missing("url")
		}
		return v.saveLink(link)
	}
	return badMessage("This kind of change is not known.")
}

func (v *vault) changeHighlights(url string, change func(string) string) error {
	notes, err := v.notes(highlightsFolder)
	if err != nil {
		return err
	}
	if file := find(notes, "highlights_of", url); file != nil {
		return v.edit(file.path, change)
	}
	n, _, err := v.article(url)
	if err != nil {
		return err
	}
	name, properties := fileNameOf(hostOf(url)), "highlights_of: "+jsonOf(url)
	if n != nil {
		name = n.name
		properties += "\narticle: " + jsonOf("[["+name+"]]")
	}
	return v.newHighlights(highlightsFolder, name+"-highlights", properties, change)
}

func (v *vault) highlightBook(m message, change func(string) string) error {
	file, title, author := oneLine(m.Body.File), oneLine(m.Body.Title), oneLine(m.Body.Author)
	notes, err := v.notes(booksFolder)
	if err != nil {
		return err
	}
	for _, n := range notes {
		if n.properties["file"].Value == file {
			return v.edit(n.path, change)
		}
	}
	properties := "book: " + jsonOf(title) + "\nauthor: " + jsonOf(author) + "\nfile: " + jsonOf(file)
	return v.newHighlights(booksFolder, fileNameOf(cmp.Or(title, file)), properties, change)
}

// newHighlights makes a highlights file, when the change puts something in it.
func (v *vault) newHighlights(folder, name, properties string, change func(string) string) error {
	empty := newHighlightsFile(properties)
	return v.edit(v.freePath(folder, name), func(text string) string {
		// There is a text when somebody made the file in this very moment.
		if after := change(cmp.Or(text, empty)); after != empty {
			return after
		}
		return text
	})
}

func (v *vault) moveArticle(url, folder string) error {
	n, from, err := v.article(url)
	if err != nil {
		return err
	}
	if n != nil && from != folder {
		if err := v.move(*n, folder); err != nil {
			return err
		}
	}
	if folder != archiveFolder {
		return nil
	}
	return v.changePositions(func(positions map[string]position) { delete(positions, url) })
}

// saveLink puts a link on the list. Dots fetches the page when Obsidian is open.
// Saving an article again brings it back from the archive.
func (v *vault) saveLink(link string) error {
	link = cleanURL(link)
	n, folder, err := v.article(link)
	if err != nil {
		return err
	}
	if folder == archiveFolder {
		return v.move(*n, laterFolder)
	}
	if n != nil {
		return nil
	}
	return v.edit(linksFile, func(list string) string {
		for _, known := range urlInText.FindAllString(list, -1) {
			if cleanURL(known) == link {
				return list
			}
		}
		if list != "" && !strings.HasSuffix(list, "\n") {
			list += "\n"
		}
		return list + "- [ ] " + link + "\n"
	})
}

type position struct {
	// From 0 to 1.
	Progress float64 `json:"progress"`
	At       string  `json:"at"`
}

// setProgress: the most recent position wins. An archived article has none.
func (v *vault) setProgress(url string, progress float64, at string) error {
	when, err := time.Parse(time.RFC3339, at)
	if err != nil {
		return missing("at")
	}
	_, folder, err := v.article(url)
	if err != nil || folder == archiveFolder {
		return err
	}
	if now := time.Now(); when.After(now) {
		// A clock that is ahead would win from every later position.
		when = now
	}
	next := position{math.Round(progress*10000) / 10000, when.UTC().Format("2006-01-02T15:04:05.000Z")}
	return v.changePositions(func(positions map[string]position) {
		if next.At > positions[url].At {
			positions[url] = next
		}
	})
}

func (v *vault) changePositions(change func(map[string]position)) error {
	return v.edit(progressFile, func(text string) string {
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

// Web addresses and names, by the rules of Dots (obsidian/src/reading)

var (
	webAddress = regexp.MustCompile(`(?i)^https?://([^\s/?#]+)`)
	urlInText  = regexp.MustCompile(`(?i)https?://[^\s<>"]+`)
	fragment   = regexp.MustCompile(`#?:~:text=.*$`)
	tracking   = regexp.MustCompile(`(?i)^(?:utm_.*|_?hsenc|_?hsmi|hsctatracking|__hs[a-z]*|mc_[ce]id|fbclid|gclid|gclsrc|dclid|gbraid|wbraid|msclkid|yclid|twclid|ttclid|li_fat_id|igshid|igsh|_gl|_ga|mkt_tok|oly_(?:anon|enc)_id|vero_(?:id|conv)|wickedid|srsltid|_openstat|cmpid|ref_src|ref_url|s_kwcid|__readwiseLocation)$`)
	// The `si` of a shared video. On other sites it can mean something.
	youTubeTracking = regexp.MustCompile(`(?i)^(?:si|pp|feature)$`)
	youTube         = regexp.MustCompile(`^(?:(?:www|m|music)\.)?(?:youtube\.com|youtu\.be)$`)
	notInName       = regexp.MustCompile(`[#|^\[\]<>:"/\\?*\p{Cc}]`)
)

// hostOf is empty for what is not a web address.
func hostOf(address string) string {
	if parts := webAddress.FindStringSubmatch(address); parts != nil {
		return strings.ToLower(parts[1])
	}
	return ""
}

func isYouTube(address string) bool {
	return youTube.MatchString(hostOf(address))
}

// cleanURL is the address without tracking. This is the ID of an article.
func cleanURL(address string) string {
	url := fragment.ReplaceAllString(strings.TrimSpace(address), "")
	page, hash := url, ""
	if at := strings.Index(url, "#"); at != -1 {
		page, hash = url[:at], url[at:]
	}
	page, query, _ := strings.Cut(page, "?")
	params := strings.Split(query, "&")
	var kept []string
	for _, param := range params {
		name, _, _ := strings.Cut(param, "=")
		if !tracking.MatchString(name) && !(isYouTube(url) && youTubeTracking.MatchString(name)) {
			kept = append(kept, param)
		}
	}
	// Left as it was when there is no tracking.
	if len(kept) == len(params) {
		return url
	}
	if len(kept) > 0 {
		page += "?" + strings.Join(kept, "&")
	}
	return page + hash
}

// fileNameOf is the file name Web Clipper would give the note. A name is at most
// 255 bytes, and "-highlights.md" can come behind it.
func fileNameOf(title string) string {
	name := strings.TrimSpace(strings.TrimLeft(notInName.ReplaceAllString(title, ""), "."))
	name = strings.ToValidUTF8(name[:min(len(name), 200)], "")
	return cmp.Or(strings.TrimSpace(name), "Untitled")
}

func oneLine(text string) string {
	return strings.Join(strings.Fields(text), " ")
}

// The files of the vault, for a program next to Obsidian and iCloud. It only
// reaches Reading and Clippings, and os.Root follows no link out of them.

type vault struct {
	// By their name in the vault: Reading and Clippings.
	roots map[string]*os.Root
	// The notes as they were read last, by path.
	known map[string]note
}

type note struct {
	// From the vault, like Reading/Inbox/Title.md.
	path       string
	name       string
	properties map[string]yaml.Node
	// Of the file, to see whether it changed.
	size    int64
	changed time.Time
}

// notDownloaded: iCloud has not brought a file to this computer, so it is not
// known what is in the vault.
type notDownloaded string

func (where notDownloaded) Error() string {
	return "iCloud has not downloaded everything in " + string(where) + ". Open that folder in Finder and wait, then try again."
}

func openVault(folder string) (*vault, error) {
	root, err := os.OpenRoot(folder)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	v := &vault{roots: map[string]*os.Root{}, known: map[string]note{}}
	for _, name := range []string{"Reading", "Clippings"} {
		if err := root.MkdirAll(name, 0o755); err != nil {
			return nil, err
		}
		if v.roots[name], err = root.OpenRoot(name); err != nil {
			return nil, err
		}
	}
	return v, nil
}

func (v *vault) at(file string) (*os.Root, string) {
	name, rest, _ := strings.Cut(file, "/")
	return v.roots[name], cmp.Or(rest, ".")
}

// notes are the notes in a folder and the folders in it, by name.
func (v *vault) notes(folder string) ([]note, error) {
	root, start := v.at(folder)
	top, _, _ := strings.Cut(folder, "/")
	var notes []note
	err := fs.WalkDir(root.FS(), start, func(name string, entry fs.DirEntry, err error) error {
		hidden := name != "." && strings.HasPrefix(path.Base(name), ".")
		switch {
		case errors.Is(err, fs.ErrNotExist):
			return nil
		case err != nil:
			return err
		case hidden && strings.HasSuffix(name, ".icloud"):
			return notDownloaded(folder)
		case hidden && entry.IsDir():
			return fs.SkipDir
		case hidden || !entry.Type().IsRegular() || path.Ext(name) != ".md":
			return nil
		}
		note, err := v.note(path.Join(top, name), entry)
		notes = append(notes, note)
		return err
	})
	// Title comes before Title 1.
	slices.SortFunc(notes, func(a, b note) int { return strings.Compare(a.name, b.name) })
	return notes, err
}

func (v *vault) note(file string, entry fs.DirEntry) (note, error) {
	info, err := entry.Info()
	if err != nil {
		return note{}, err
	}
	if known := v.known[file]; known.size == info.Size() && known.changed.Equal(info.ModTime()) {
		return known, nil
	}
	text, err := v.read(file)
	if err != nil {
		return note{}, err
	}
	n := note{path: file, name: strings.TrimSuffix(path.Base(file), ".md"), size: info.Size(), changed: info.ModTime()}
	if parts := frontMatter.FindStringSubmatch(text); parts != nil {
		// Broken properties are as good as none, as in Obsidian.
		yaml.Unmarshal([]byte(parts[1]), &n.properties)
	}
	v.known[file] = n
	return n, nil
}

var linkName = regexp.MustCompile(`^\[\[(?:.*\|)?(.*)\]\]$`)

// property is a property as plain text, with a list in one line and links as their name.
func (n note) property(name string) string {
	node := n.properties[name]
	items := node.Content
	if node.Kind == yaml.ScalarNode {
		items = []*yaml.Node{&node}
	}
	var texts []string
	for _, item := range items {
		if text := linkName.ReplaceAllString(item.Value, "$1"); text != "" {
			texts = append(texts, text)
		}
	}
	return strings.Join(texts, ", ")
}

// address is a property with a web address, without tracking.
func (n note) address(name string) string {
	address := cleanURL(n.properties[name].Value)
	if hostOf(address) == "" {
		return ""
	}
	return address
}

// exists is also true for a file that iCloud keeps elsewhere.
func (v *vault) exists(file string) bool {
	root, name := v.at(file)
	_, err := root.Lstat(name)
	_, elsewhere := root.Lstat(path.Join(path.Dir(name), "."+path.Base(name)+".icloud"))
	return err == nil || elsewhere == nil
}

// read is empty when there is no such file.
func (v *vault) read(file string) (string, error) {
	root, name := v.at(file)
	text, err := root.ReadFile(name)
	if !errors.Is(err, fs.ErrNotExist) {
		return string(text), err
	}
	if v.exists(file) {
		return "", notDownloaded(file)
	}
	return "", nil
}

// edit changes a text file, and makes it when it is missing. The new text is
// written whole under another name and then put in place, after a last look that
// nobody changed the file meanwhile.
func (v *vault) edit(file string, change func(text string) string) error {
	root, name := v.at(file)
	for {
		before, err := v.read(file)
		if err != nil {
			return err
		}
		after := change(before)
		if after == before {
			return nil
		}
		if err := root.MkdirAll(path.Dir(name), 0o755); err != nil {
			return err
		}
		// Obsidian and iCloud leave names with a dot in front alone.
		draft := path.Join(path.Dir(name), ".cobble.tmp")
		out, err := root.Create(draft)
		if err != nil {
			return err
		}
		_, err = out.WriteString(after)
		if err := errors.Join(err, out.Sync(), out.Close()); err != nil {
			return err
		}
		// Somebody may have typed in it since it was read: then start again with
		// that text.
		if now, err := v.read(file); err != nil || now != before {
			root.Remove(draft)
			continue
		}
		return root.Rename(draft, name)
	}
}

// move puts a note in another folder of Reading, under a name that is free there.
func (v *vault) move(n note, folder string) error {
	root, from := v.at(n.path)
	_, to := v.at(v.freePath(folder, n.name))
	if err := root.MkdirAll(path.Dir(to), 0o755); err != nil {
		return err
	}
	return root.Rename(from, to)
}

// freePath is Title.md, Title 1.md and so on.
func (v *vault) freePath(folder, name string) string {
	file := path.Join(folder, name+".md")
	for i := 1; v.exists(file); i++ {
		file = path.Join(folder, fmt.Sprintf("%s %d.md", name, i))
	}
	return file
}
