package main

// Dots reads and writes the same format: obsidian/src/reading/highlights.ts

import (
	"cmp"
	"regexp"
	"strings"
	"unicode"
)

const rule = "***"

var (
	quoteLine   = regexp.MustCompile(`^ {0,3}> ?`)
	fenceLine   = regexp.MustCompile("^ {0,3}(`{3,}|~{3,})")
	frontMatter = regexp.MustCompile(`^---[ \t]*\r?\n([\s\S]*?\r?\n)?---[ \t]*(?:\r?\n|$)`)
	drawings    = regexp.MustCompile(`^(?:\s*!\[\[[^\]\r\n]*\.excalidraw(?:[|#][^\]\r\n]*)?\]\][ \t]*(?:\r?\n|$))+`)

	invisible = strings.NewReplacer("\u00ad", "", "\u200b", "", "\u2060", "", "\ufeff", "")
	// The half space of Persian and emoji joiners, which not every device keeps, and
	// the backslash of cleanNote.
	uncertain = strings.NewReplacer("\u200c", "", "\u200d", "", `\`, "")
)

type highlight struct {
	Text    string `json:"text"`
	Context string `json:"context"`
	Note    string `json:"note"`
}

type entry struct {
	highlight
	start, end         int
	noteStart, noteEnd int
}

type highlightsFile struct {
	note               string
	noteStart, noteEnd int
	entries            []entry
}

type line struct {
	text       string
	start, end int
}

type quote struct {
	from, to int
	context  int
}

func newHighlightsFile(properties string) string {
	return "---\n" + properties + "\n---\n\n" + rule + "\n"
}

func parseHighlights(file string) highlightsFile {
	bodyStart := len(frontMatter.FindString(file))
	bodyStart += len(drawings.FindString(file[bodyStart:]))
	var lines []line
	at := bodyStart
	for l := range strings.SplitAfterSeq(file[bodyStart:], "\n") {
		lines = append(lines, line{text: strings.TrimSuffix(l, "\n"), start: at, end: at + len(l)})
		at += len(l)
	}
	f := highlightsFile{noteStart: bodyStart, noteEnd: bodyStart}
	start := 0
	for i := 0; i <= len(lines); i++ {
		if i == len(lines) || isRule(lines[i].text) {
			f.entries = append(f.entries, entriesBetween(file, lines, start, i)...)
			start = i + 1
		}
	}
	for _, l := range lines {
		if len(f.entries) > 0 && l.start == f.entries[0].start {
			break
		}
		text := strings.TrimSpace(l.text)
		if text == "" || text == rule {
			continue
		}
		if f.noteStart == f.noteEnd {
			f.noteStart = l.start + strings.Index(l.text, text)
		}
		f.noteEnd = l.start + len(trimRight(l.text))
	}
	f.note = file[f.noteStart:f.noteEnd]
	return f
}

// A quote in a note is no highlight, unless a context line follows it: then the
// rule in between is gone.
func entriesBetween(file string, lines []line, from, to int) []entry {
	firstText := from
	for firstText < to && strings.TrimSpace(lines[firstText].text) == "" {
		firstText++
	}
	var starts []quote
	for i, q := range quotesBetween(lines, from, to) {
		if q.context != -1 || i == 0 && (from > 0 || q.from == firstText) {
			starts = append(starts, q)
		}
	}
	var entries []entry
	for i, q := range starts {
		bodyEnd, end := len(file), len(file)
		if i+1 < len(starts) {
			bodyEnd = lines[starts[i+1].from].start
			end = bodyEnd
		} else if to < len(lines) {
			bodyEnd, end = lines[to].start, lines[to].end
		}
		var text []string
		for _, l := range lines[q.from : q.to+1] {
			text = append(text, strings.TrimSpace(quoteLine.ReplaceAllString(l.text, "")))
		}
		head := lines[max(q.to, q.context)]
		e := entry{start: lines[q.from].start, end: end, noteStart: head.start + len(trimRight(head.text))}
		e.Text = strings.TrimSpace(strings.Join(text, "\n"))
		if q.context != -1 {
			e.Context = collapse(strings.TrimPrefix(head.text, "Context:"))
		}
		body := file[e.noteStart:bodyEnd]
		e.Note = strings.TrimSpace(body)
		e.noteStart += strings.Index(body, e.Note)
		e.noteEnd = e.noteStart + len(e.Note)
		entries = append(entries, e)
	}
	return entries
}

func quotesBetween(lines []line, from, to int) []quote {
	var quotes []quote
	fence := ""
	for i := from; i < to; i++ {
		fence = fenceAfter(lines[i].text, fence)
		if fence != "" || !quoteLine.MatchString(lines[i].text) {
			continue
		}
		start := i
		for i+1 < to && quoteLine.MatchString(lines[i+1].text) {
			i++
		}
		after := i + 1
		for after < to && strings.TrimSpace(lines[after].text) == "" {
			after++
		}
		if after == to || !strings.HasPrefix(lines[after].text, "Context:") {
			after = -1
		}
		quotes = append(quotes, quote{from: start, to: i, context: after})
	}
	return quotes
}

func fenceAfter(line, open string) string {
	mark := fenceLine.FindStringSubmatch(line)
	switch {
	case mark == nil || !strings.HasPrefix(mark[1], open):
		return open
	case open == "":
		return mark[1]
	}
	return ""
}

func isRule(line string) bool {
	return trimRight(line) == rule
}

func addHighlight(file string, h highlight, was string, exact bool) string {
	if e := findEntry(parseHighlights(file).entries, h, exact); e != nil {
		return setNote(file, *e, mergeNote(e.Note, cleanNote(h.Note), was))
	}
	return appendHighlight(file, h)
}

func appendHighlight(file string, h highlight) string {
	var text []string
	for l := range strings.SplitSeq(strings.TrimSpace(h.Text), "\n") {
		text = append(text, strings.TrimSpace("> "+strings.TrimSpace(l)))
	}
	parts := []string{strings.Join(text, "\n")}
	if context := collapse(h.Context); context != "" {
		parts = append(parts, "Context: "+context)
	}
	if note := cleanNote(h.Note); note != "" {
		parts = append(parts, note)
	}
	for !strings.HasSuffix(file, "\n\n") {
		file += "\n"
	}
	if before := trimRight(file); !isRule(before[strings.LastIndex(before, "\n")+1:]) {
		file += rule + "\n\n"
	}
	return file + strings.Join(append(parts, rule), "\n\n") + "\n"
}

// A word is a highlight too: its sentence is the context, and its meaning the note.
func addWords(list string, words []highlight) string {
	known := map[string]bool{}
	for _, e := range parseHighlights(list).entries {
		known[strings.ToLower(comparable(e.Text))] = true
	}
	for _, w := range words {
		word := strings.ToLower(comparable(w.Text))
		if word == "" || known[word] {
			continue
		}
		known[word] = true
		list = appendHighlight(cmp.Or(list, rule+"\n"), w)
	}
	return list
}

func removeHighlight(file string, h highlight, was string) string {
	// Not another place with the same word.
	e := findEntry(parseHighlights(file).entries, h, true)
	if e == nil || e.Note != "" && !same(was, e.Note) {
		return file
	}
	before, after := file[:e.start], strings.TrimPrefix(file[e.end:], "\n")
	if after == "" && strings.HasSuffix(before, "\n\n") {
		return strings.TrimSuffix(before, "\n")
	}
	return before + after
}

func setArticleNote(file, text, was string) string {
	f := parseHighlights(file)
	text = cleanNote(text)
	if strings.HasPrefix(text, ">") {
		// It would be read as a highlight.
		text = `\` + text
	}
	next := mergeNote(f.note, text, was)
	if f.note != "" || next == "" {
		return file[:f.noteStart] + next + file[f.noteEnd:]
	}
	after := strings.TrimLeftFunc(file[f.noteEnd:], unicode.IsSpace)
	if first, _, _ := strings.Cut(after, "\n"); !isRule(first) {
		after = rule + "\n\n" + after
	}
	return trimRight(file[:f.noteEnd]) + "\n\n" + next + "\n\n" + after
}

// Both notes stay when the sender did not know the old one. One that the sender did not
// change stays as it is here.
func mergeNote(current, next, was string) string {
	a, b := comparable(current), comparable(next)
	switch {
	case a == b, a != "" && same(next, was):
		return current
	case same(was, current) || strings.Contains(b, a):
		return next
	case strings.Contains(a, b):
		return current
	}
	return current + "\n\n" + next
}

// The Kobo can see the end of a sentence in another place.
func findEntry(entries []entry, h highlight, exact bool) *entry {
	wanted := letters(h.Context)
	var alike, unknown *entry
	for i := range entries {
		e := &entries[i]
		if !same(e.Text, h.Text) {
			continue
		}
		context := letters(e.Context)
		switch {
		case context == wanted:
			return e
		case context == "":
			unknown = cmp.Or(unknown, e)
		case strings.Contains(context, wanted) || strings.Contains(wanted, context):
			alike = cmp.Or(alike, e)
		}
	}
	if exact {
		return nil
	}
	return cmp.Or(alike, unknown)
}

func setNote(file string, e entry, note string) string {
	if note == e.Note {
		return file
	}
	if e.Note != "" && note != "" {
		return file[:e.noteStart] + note + file[e.noteEnd:]
	}
	if note != "" {
		note = "\n\n" + note
	}
	return trimRight(file[:e.noteStart]) + note + cmp.Or(file[e.noteEnd:], "\n")
}

func cleanNote(note string) string {
	lines := strings.Split(strings.TrimSpace(note), "\n")
	open := ""
	for i, l := range lines {
		if isRule(l) {
			lines[i] = `\*\*\*`
		} else if strings.HasPrefix(l, "Context:") {
			lines[i] = `\` + l
		}
		open = fenceAfter(l, open)
	}
	if open != "" {
		lines = append(lines, open)
	}
	return strings.Join(lines, "\n")
}

func trimRight(text string) string {
	return strings.TrimRightFunc(text, unicode.IsSpace)
}

func collapse(text string) string {
	return strings.Join(strings.Fields(invisible.Replace(text)), " ")
}

func comparable(text string) string {
	return uncertain.Replace(collapse(text))
}

func same(a, b string) bool {
	return comparable(a) == comparable(b)
}

func letters(text string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			return r
		}
		return -1
	}, strings.ToLower(text))
}
