package main

// The text of an article for the Kobo: its Markdown as HTML, read like Obsidian
// does, with only the text, its structure, its pictures and links to the web.
// The Kobo finds highlights by their text, so the text has to be the same as in
// Obsidian.

import (
	"bytes"
	"regexp"
	"slices"
	"strings"

	"github.com/yuin/goldmark"
	"github.com/yuin/goldmark/extension"
	goldhtml "github.com/yuin/goldmark/renderer/html"
	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

// Code and addresses stay as they are.
const untouched = "(?s:```.*?```)|`[^`\n]*`|(?:https?:|data:)[^\\s<>)]+"

func outside(pattern string) *regexp.Regexp {
	return regexp.MustCompile(untouched + "|" + pattern)
}

var (
	isUntouched = regexp.MustCompile("^(?:" + untouched + ")")
	// What only Obsidian reads, and the same for everybody.
	obsidianOnly = []struct {
		sign    string
		pattern *regexp.Regexp
		with    string
	}{
		// Comments, files of the vault, links to notes, the kind of a callout, ==marked==.
		{"%%", outside(`(?s:%%.*?%%)`), ""},
		{"![[", outside(`!\[\[[^\[\]\n]*\]\]`), ""},
		{"[[", outside(`\[\[(?:[^\[\]|\n]*\|)?([^\[\]\n]*)\]\]`), "$1"},
		{"[!", outside(`(?m:^)((?:[ \t]*>)+[ \t]*)\[![^\]\n]*\][+-]?[ \t]*`), "$1"},
		{"==", outside(`==([^\s=](?:(?:` + untouched + `|.)*?[^\s=])?)==`), "<mark>$1</mark>"},
	}
	// $a^2$ is a formula, the price of $5 and $6 is not.
	formula     = outside(`\$\$([^$]+)\$\$|\$([^\s$](?:[^$\n]*[^\s$])?)\$(\D|$)`)
	punctuation = regexp.MustCompile(`[[:punct:]]`)

	allowedAddress = regexp.MustCompile(`(?i)^(?:https?:|mailto:|data:image/|#)`)
	elements       = strings.Fields(`a abbr article b blockquote br caption cite code col colgroup dd del details dfn div dl dt em
		figcaption figure h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p pre q s samp section small span strong sub
		summary sup table tbody td tfoot th thead tr u ul var wbr`)
	// Left out with all that is in them. Of any other element the text stays.
	leftOut    = strings.Fields(`script style svg iframe noscript button`)
	attributes = strings.Fields(`href src alt title width height align colspan rowspan start id dir lang`)
	// Each finds its own direction, for text in Persian.
	directed = strings.Fields(`p blockquote h1 h2 h3 h4 h5 h6 li`)

	markdown = goldmark.New(
		goldmark.WithExtensions(extension.GFM, extension.NewFootnote(extension.WithFootnoteBacklinkHTML(""))),
		goldmark.WithRendererOptions(goldhtml.WithHardWraps(), goldhtml.WithUnsafe()))
)

// htmlOf is empty when there is nothing to read.
func htmlOf(text string) string {
	for _, each := range obsidianOnly {
		text = rewrite(text, each.sign, each.pattern, func(found string) string {
			return each.pattern.ReplaceAllString(found, each.with)
		})
	}
	// A formula stays as it is written: nothing in it is Markdown.
	text = rewrite(text, "$", formula, func(found string) string {
		parts := formula.FindStringSubmatch(found)
		return punctuation.ReplaceAllString(strings.TrimSpace(parts[1]+parts[2]), `\$0`) + parts[3]
	})
	var out bytes.Buffer
	markdown.Convert([]byte(text), &out)
	body := &html.Node{Type: html.ElementNode, Data: "body", DataAtom: atom.Body}
	nodes, _ := html.ParseFragment(&out, body)
	for _, n := range nodes {
		body.AppendChild(n)
	}
	clean(body)
	out.Reset()
	for n := range body.ChildNodes() {
		html.Render(&out, n)
	}
	return strings.TrimSpace(out.String())
}

// rewrite changes what the pattern finds outside code and addresses. The sign is
// in all of it: most articles do not have it, and looking for that is fast.
func rewrite(text, sign string, pattern *regexp.Regexp, change func(found string) string) string {
	if !strings.Contains(text, sign) {
		return text
	}
	return pattern.ReplaceAllStringFunc(text, func(found string) string {
		if isUntouched.MatchString(found) {
			return found
		}
		return change(found)
	})
}

// clean keeps the elements and attributes that are allowed, with links and
// pictures only from the web.
func clean(parent *html.Node) {
	for _, n := range slices.Collect(parent.ChildNodes()) {
		if n.Type == html.TextNode {
			continue
		}
		if n.Type != html.ElementNode || slices.Contains(leftOut, n.Data) {
			parent.RemoveChild(n)
			continue
		}
		clean(n)
		var kept []html.Attribute
		hasAddress := false
		for _, a := range n.Attr {
			isAddress := a.Key == "href" || a.Key == "src"
			if slices.Contains(attributes, a.Key) && (!isAddress || allowedAddress.MatchString(a.Val)) {
				kept = append(kept, a)
				hasAddress = hasAddress || isAddress
			}
		}
		if slices.Contains(directed, n.Data) && (parent.Data == "body" || n.Data == "li") {
			kept = append(kept, html.Attribute{Key: "dir", Val: "auto"})
		}
		n.Attr = kept
		if !slices.Contains(elements, n.Data) || (n.Data == "a" || n.Data == "img") && !hasAddress {
			for _, child := range slices.Collect(n.ChildNodes()) {
				n.RemoveChild(child)
				parent.InsertBefore(child, n)
			}
			parent.RemoveChild(n)
		}
	}
}
