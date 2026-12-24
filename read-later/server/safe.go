package main

// Text from the Kobo, before it goes into a note: nothing in it runs, its links
// go to the web, it stays in its own place in the file and brings no HTML.
// Doing it twice changes nothing more.

import (
	"regexp"
	"strings"
	"unicode"
)

var (
	fence = regexp.MustCompile("(?m)^((?:[ \t]*(?:>|[-*+]|\\d+[.)]))*[ \t]*(?:`{3,}|~{3,}))([^`\n]+)$")
	// Code blocks that are only colored. Dataview for one runs the blocks in its own language.
	colored = regexp.MustCompile(`(?i)^` + space + `*(?:js|javascript|jsx|ts|typescript|tsx|json|ya?ml|toml|html|xml|css|scss|sql|sh|bash|shell|zsh|fish|console|py|python|rb|ruby|go|rs|rust|java|kotlin|swift|c|cpp|c\+\+|cs|csharp|php|lua|r|diff|haskell|elixir|zig|nix|text|plaintext)` + space + `*$`)
	// What Dataview and Templater run. The zero width space cannot be seen.
	commands = strings.NewReplacer("`$=", "`\u200b$=", "<%", "<\u200b%")

	linkStart       = regexp.MustCompile(`\]\(`)
	definitionStart = regexp.MustCompile(`(?m)^([ \t]*)\[([^\]\n]+)\]:`)
	scheme          = regexp.MustCompile(`^` + space + `*<?([a-zA-Z][a-zA-Z0-9+.-]*:)`)
	webScheme       = regexp.MustCompile(`(?i)^(?:https?:|mailto:|data:image/)`)

	tagStart     = regexp.MustCompile(`^<[a-zA-Z/!?]`)
	contextStart = regexp.MustCompile(`^(` + space + `*)Context:`)
	quoteStart   = regexp.MustCompile(`^(` + space + `*)>`)
)

// webText has no code that another plugin runs, and no link that opens a file or
// another app: Obsidian writes a note for some obsidian:// links.
func webText(text string) string {
	text = fence.ReplaceAllStringFunc(text, func(line string) string {
		parts := fence.FindStringSubmatch(line)
		if colored.MatchString(parts[2]) {
			return line
		}
		return parts[1]
	})
	text = commands.Replace(text)
	text = beforeOtherLink(text, linkStart, `]\(`)
	return beforeOtherLink(text, definitionStart, `$1\[$2]:`)
}

// beforeOtherLink replaces what comes right before an address that is not one of the web.
func beforeOtherLink(text string, start *regexp.Regexp, with string) string {
	var out []byte
	done := 0
	for _, at := range start.FindAllStringSubmatchIndex(text, -1) {
		rest := text[at[1]:]
		if other := scheme.FindStringSubmatchIndex(rest); other != nil && !webScheme.MatchString(rest[other[2]:]) {
			out = append(out, text[done:at[0]]...)
			out = start.ExpandString(out, with, text, at)
			done = at[1]
		}
	}
	return string(append(out, text[done:]...))
}

// plain has no control characters, which could act as a line break or hide text.
func plain(text string) string {
	text = strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\r", "\n")
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\t' && r != '\n' || r == '\u2028' || r == '\u2029' {
			return ' '
		}
		return r
	}, text)
}

// safePassage is the passage itself. It has to stay as it is in the article, or
// it is not found there again.
func safePassage(text string) string {
	return webText(plain(text))
}

// safeNote has no HTML, no end of its own place, no start of another highlight,
// and a code block that is opened is closed.
func safeNote(text string) string {
	text = webText(plain(text))
	var out strings.Builder
	for i := range len(text) {
		if tagStart.MatchString(text[i:min(i+2, len(text))]) && (i == 0 || text[i-1] != '\\') {
			out.WriteByte('\\')
		}
		out.WriteByte(text[i])
	}
	open := ""
	lines := strings.Split(out.String(), "\n")
	for i, l := range lines {
		if ruleLine.MatchString(l) {
			l = `\*\*\*` + l[len(rule):]
		}
		lines[i] = contextStart.ReplaceAllString(l, `$1\Context:`)
		open = fenceAfter(l, open)
	}
	if open != "" {
		lines = append(lines, open)
	}
	return strings.Join(lines, "\n")
}

// safeArticleNote is the note about the whole article. One that starts with a
// quote would be read as a highlight.
func safeArticleNote(text string) string {
	return quoteStart.ReplaceAllString(safeNote(text), `$1\>`)
}

// safeLine is one line of text in the note: the sentence around a passage.
func safeLine(text string) string {
	return trim(spaces.ReplaceAllString(safeNote(text), " "))
}

// safeName is one line for a property or a file name: a title, an author.
func safeName(text string) string {
	return trim(spaces.ReplaceAllString(plain(text), " "))
}

// makeSafe makes everything the Kobo wrote in a message safe before any of it is used.
func (m message) makeSafe() {
	text, note := safePassage, safeNote
	if m.Kind == "article_note" {
		text, note = safeArticleNote, safeArticleNote
	}
	clean := map[string]func(string) string{
		"text": text, "note": note, "was": note,
		"context": safeLine, "to": safeLine, "url": safeLine,
		"file": safeName, "title": safeName, "author": safeName,
	}
	for name, value := range m.Body {
		if text, ok := value.(string); ok && clean[name] != nil {
			m.Body[name] = clean[name](text)
		}
	}
}
