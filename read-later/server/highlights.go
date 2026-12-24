package main

// The highlights file. Its format is that of Dots, which reads and writes it too
// (obsidian/src/reading/highlights.ts). You also type in it by hand, so a change
// touches only the text it is about and everything else stays as it is, byte for
// byte.

import (
	"regexp"
	"slices"
	"strings"
)

const rule = "***"

var (
	ruleLine    = regexp.MustCompile(`^\*\*\*` + space + `*$`)
	quoteLine   = regexp.MustCompile(`^ {0,3}>`)
	quoteMark   = regexp.MustCompile(`^ {0,3}> ?`)
	fenceLine   = regexp.MustCompile("^ {0,3}(`{3,}|~{3,})")
	frontMatter = regexp.MustCompile(`^---[ \t]*\r?\n([\s\S]*?\r?\n)?---[ \t]*(?:\r?\n|$)`)
	// Right under the properties. They are not part of the note about the article.
	drawings = regexp.MustCompile(`^(?:` + space + `*!\[\[[^\]\r\n]*\.excalidraw(?:[|#][^\]\r\n]*)?\]\][ \t]*(?:\r?\n|$))+`)

	firstLineEnd = regexp.MustCompile(`^\r?\n`)
	lastLineEnd  = regexp.MustCompile(`\n\r?\n$`)
	rulesBefore  = regexp.MustCompile(`^(?:` + space + `*\*\*\*[ \t\r]*(?:\n|$))*` + space + `*`)
	rulesAfter   = regexp.MustCompile(space + `*(?:(?:^|\n)\*\*\*` + space + `*)*$`)
)

// A highlight as the Kobo gets it.
type highlight struct {
	// With an empty line between paragraphs.
	Text string `json:"text"`
	// The sentence around it. Empty when the passage is long enough itself.
	Context string `json:"context"`
	Note    string `json:"note"`
}

type entry struct {
	highlight
	// Where the entry is in the file, with the line that closes it.
	start, end int
	// Where its note is. Both are the end of the text before it when there is none.
	noteStart, noteEnd int
}

type highlightsFile struct {
	// The note about the whole article.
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
	// The line with the context, or -1.
	context int
}

func newHighlightsFile(frontMatter string) string {
	return "---\n" + frontMatter + "\n---\n\n" + rule + "\n"
}

func parseHighlights(file string) highlightsFile {
	bodyStart := len(frontMatter.FindString(file))
	bodyStart += len(drawings.FindString(file[bodyStart:]))
	lines := splitLines(file)
	from := slices.IndexFunc(lines, func(l line) bool { return l.start >= bodyStart })
	if from == -1 {
		from = len(lines)
	}
	var entries []entry
	start := from
	for i := from; i <= len(lines); i++ {
		closed := i < len(lines) && ruleLine.MatchString(lines[i].text)
		if closed || i == len(lines) {
			entries = append(entries, entriesBetween(file, lines, start, i, closed, start == from)...)
			start = i + 1
		}
	}
	noteEnd := len(file)
	if len(entries) > 0 {
		noteEnd = entries[0].start
	}
	part := file[bodyStart:noteEnd]
	noteStart := bodyStart + len(rulesBefore.FindString(part))
	noteEnd = bodyStart + rulesAfter.FindStringIndex(part)[0]
	if noteStart >= noteEnd {
		noteStart, noteEnd = bodyStart, bodyStart
	}
	return highlightsFile{note: file[noteStart:noteEnd], noteStart: noteStart, noteEnd: noteEnd, entries: entries}
}

// entriesBetween are the entries between two lines with a rule. Normally that is
// one, which starts with the first quote. Quotes after it belong to the note,
// unless a context line follows them: then the rule in between is gone. Before
// the first rule is the note about the article, and that can have quotes in it too.
func entriesBetween(file string, lines []line, from, to int, closed, inArticleNote bool) []entry {
	firstText := from
	for firstText < to && trim(lines[firstText].text) == "" {
		firstText++
	}
	var starts []quote
	for i, q := range quotesBetween(lines, from, to) {
		if q.context != -1 || i == 0 && (!inArticleNote || q.from == firstText) {
			starts = append(starts, q)
		}
	}
	var entries []entry
	for i, q := range starts {
		bodyEnd := len(file)
		last := i == len(starts)-1
		if !last {
			bodyEnd = lines[starts[i+1].from].start
		} else if to < len(lines) {
			bodyEnd = lines[to].start
		}
		head := lines[max(q.to, q.context)]
		contentEnd := head.start + len(trimRight(head.text))
		note := trim(file[contentEnd:bodyEnd])
		noteStart := contentEnd
		if note != "" {
			noteStart += strings.Index(file[contentEnd:bodyEnd], note)
		}
		e := entry{start: lines[q.from].start, end: bodyEnd, noteStart: noteStart, noteEnd: noteStart + len(note)}
		if closed && last {
			e.end = lines[to].end
		}
		var text []string
		for _, l := range lines[q.from : q.to+1] {
			text = append(text, trim(quoteMark.ReplaceAllString(l.text, "")))
		}
		e.Text, e.Note = trim(strings.Join(text, "\n")), note
		if q.context != -1 {
			e.Context = collapse(strings.TrimPrefix(head.text, "Context:"))
		}
		entries = append(entries, e)
	}
	return entries
}

// fenceAfter is the fence of the code block that is open after a line, "" when
// none is. `open` is the one before it.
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
		for after < to && trim(lines[after].text) == "" {
			after++
		}
		if after == to || !strings.HasPrefix(lines[after].text, "Context:") {
			after = -1
		}
		quotes = append(quotes, quote{from: start, to: i, context: after})
	}
	return quotes
}

// `known` are the notes that the sender of a change knew. Only those are
// replaced or removed.

// addHighlight adds a highlight, or its note when the passage is already there.
// `find` tells which entry is the same one.
func addHighlight(file string, h highlight, known []string, find func([]entry, highlight) *entry) string {
	if e := find(parseHighlights(file).entries, h); e != nil {
		return setNote(file, *e, mergeNote(e.Note, h.Note, known))
	}
	var text []string
	for l := range strings.SplitSeq(trim(h.Text), "\n") {
		text = append(text, trimRight("> "+trim(l)))
	}
	parts := []string{strings.Join(text, "\n")}
	if context := collapse(h.Context); context != "" {
		parts = append(parts, "Context: "+context)
	}
	if note := cleanNote(h.Note); note != "" {
		parts = append(parts, note)
	}
	return closeLast(file) + strings.Join(append(parts, rule), "\n\n") + "\n"
}

// removeHighlight removes a highlight, unless it has a note that the sender did not know.
func removeHighlight(file string, h highlight, known []string) string {
	// Only this one, and not another place with the same word.
	e := findExactEntry(parseHighlights(file).entries, h)
	if e == nil || e.Note != "" && !contains(known, e.Note) {
		return file
	}
	before := file[:e.start]
	if after := firstLineEnd.ReplaceAllString(file[e.end:], ""); after != "" {
		return before + after
	}
	return lastLineEnd.ReplaceAllString(before, "\n")
}

func setArticleNote(file, text string, known []string) string {
	f := parseHighlights(file)
	next := mergeNote(f.note, text, known)
	if next == f.note {
		return file
	}
	if f.note != "" {
		return file[:f.noteStart] + next + file[f.noteEnd:]
	}
	after := strings.TrimLeftFunc(file[f.noteEnd:], isSpace)
	if first, _, _ := strings.Cut(after, "\n"); !ruleLine.MatchString(first) {
		after = rule + "\n\n" + after
	}
	return trimRight(file[:f.noteEnd]) + "\n\n" + next + "\n\n" + after
}

// mergeNote is which note to keep. The new one replaces the old one only when
// its sender knew the old one or it says the same. Otherwise both stay, because
// nothing you wrote may get lost.
func mergeNote(current, next string, known []string) string {
	note := cleanNote(next)
	a, b := comparable(current), comparable(note)
	switch {
	case a == b:
		return current
	case contains(known, current) || strings.Contains(b, a):
		return note
	case strings.Contains(a, b):
		return current
	}
	return current + "\n\n" + note
}

func contains(notes []string, note string) bool {
	return slices.ContainsFunc(notes, func(known string) bool { return same(known, note) })
}

// findEntry is the entry of a passage. The Kobo can see the end of a sentence in
// another place, so a context inside the other is the same one. An empty one says
// nothing.
func findEntry(entries []entry, h highlight) *entry {
	wanted := letters(h.Context)
	isAlike := func(context string) bool {
		return strings.Contains(context, wanted) || strings.Contains(wanted, context)
	}
	for _, fits := range []func(context string) bool{
		func(context string) bool { return context == wanted },
		func(context string) bool { return context != "" && isAlike(context) },
		isAlike,
	} {
		for i, e := range entries {
			if same(e.Text, h.Text) && fits(letters(e.Context)) {
				return &entries[i]
			}
		}
	}
	return nil
}

func findExactEntry(entries []entry, h highlight) *entry {
	for i, e := range entries {
		if same(e.Text, h.Text) && letters(e.Context) == letters(h.Context) {
			return &entries[i]
		}
	}
	return nil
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
	after := file[e.noteEnd:]
	if after == "" {
		after = "\n"
	}
	return trimRight(file[:e.noteStart]) + note + after
}

// closeLast is the file, ready for a new entry at the end.
func closeLast(file string) string {
	gap := "\n\n"
	if strings.HasSuffix(file, "\n\n") {
		gap = ""
	} else if strings.HasSuffix(file, "\n") {
		gap = "\n"
	}
	text := trimRight(file)
	if !ruleLine.MatchString(text[strings.LastIndex(text, "\n")+1:]) {
		gap += rule + "\n\n"
	}
	return file + gap
}

// cleanNote writes a line with only *** as * * *, because it would end the entry.
func cleanNote(note string) string {
	lines := strings.Split(trim(note), "\n")
	for i, l := range lines {
		if ruleLine.MatchString(l) {
			lines[i] = "* * *"
		}
	}
	return strings.Join(lines, "\n")
}

func splitLines(file string) []line {
	var lines []line
	start := 0
	for l := range strings.SplitAfterSeq(file, "\n") {
		if l != "" {
			lines = append(lines, line{text: strings.TrimSuffix(l, "\n"), start: start, end: start + len(l)})
			start += len(l)
		}
	}
	return lines
}
