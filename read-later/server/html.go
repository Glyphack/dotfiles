package main

// The text of an article for the Kobo: its Markdown as HTML, read like Obsidian
// does, with only the text, its structure, its pictures and links to the web.
// The Kobo finds highlights by their text, so the text has to be the same as in
// Obsidian.

import (
	"bytes"
	"encoding/xml"
	"html"
	"io"
	"regexp"
	"strings"
	"unicode"

	"github.com/yuin/goldmark"
	"github.com/yuin/goldmark/ast"
	"github.com/yuin/goldmark/extension"
	"github.com/yuin/goldmark/parser"
	"github.com/yuin/goldmark/renderer"
	goldhtml "github.com/yuin/goldmark/renderer/html"
	"github.com/yuin/goldmark/text"
	"github.com/yuin/goldmark/util"
)

// What only Obsidian reads: comments, files of the vault, links to notes, the
// kind of a callout, the box of a task.
var (
	comment    = regexp.MustCompile(`%%[\s\S]*?%%`)
	embed      = regexp.MustCompile(`!\[\[[^\[\]\n]*\]\]`)
	noteLink   = regexp.MustCompile(`\[\[(?:[^\[\]|\n]*\|)?([^\[\]\n]*)\]\]`)
	calloutTag = regexp.MustCompile(`(?m)^((?:[ \t]*>)+[ \t]*)\[![^\]\n]*\][+-]?[ \t]*`)
	taskBox    = regexp.MustCompile(`(?m)^((?:[ \t]*>)*[ \t]*(?:[-*+]|\d+[.)])[ \t]+)\[.\][ \t]+`)
)

var (
	link    = regexp.MustCompile(`(?i)^(?:https?:|mailto:|#)`)
	picture = regexp.MustCompile(`(?i)^(?:https?:|data:image/)`)

	elements = set(`a abbr article b blockquote br caption cite code col colgroup dd del details dfn div dl dt em
		figcaption figure h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p pre q s samp section small span strong sub
		summary sup table tbody td tfoot th thead tr u ul var wbr`)
	// Left out with all that is in them.
	leftOut    = set(`script style svg iframe button`)
	attributes = set(`href src alt title width height align colspan rowspan start id dir lang`)
	void       = set(`area base br col embed hr img input link meta param source track wbr`)
	// Each finds its own direction, for text in Persian.
	directed = set(`p blockquote h1 h2 h3 h4 h5 h6 li`)
)

func set(names string) map[string]bool {
	all := map[string]bool{}
	for _, name := range strings.Fields(names) {
		all[name] = true
	}
	return all
}

var (
	markdownParser = goldmark.WithParserOptions(parser.WithInlineParsers(
		util.Prioritized(markParser{}, 500), util.Prioritized(mathParser{}, 150)))
	extensions = goldmark.WithExtensions(extension.Table, extension.Strikethrough, extension.Linkify, extension.Footnote)
	markNodes  = renderer.WithNodeRenderers(util.Prioritized(markRenderer{}, 500))

	withoutRawHTML = goldmark.New(extensions, markdownParser,
		goldmark.WithRendererOptions(goldhtml.WithHardWraps(), markNodes))
	withRawHTML = goldmark.New(extensions, markdownParser,
		goldmark.WithRendererOptions(goldhtml.WithHardWraps(), markNodes, goldhtml.WithUnsafe()))
)

// htmlOf is empty when there is nothing to read.
func htmlOf(markdown string) (string, error) {
	markdown = comment.ReplaceAllString(markdown, "")
	markdown = embed.ReplaceAllString(markdown, "")
	markdown = noteLink.ReplaceAllString(markdown, "$1")
	markdown = calloutTag.ReplaceAllString(markdown, "$1")
	markdown = taskBox.ReplaceAllString(markdown, "$1")
	markdown = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, markdown)
	out, err := clean(withRawHTML, markdown)
	if err != nil {
		// The HTML in it is broken: then the article is there without it.
		return clean(withoutRawHTML, markdown)
	}
	return out, nil
}

// clean writes the elements and attributes that are allowed, each closed.
func clean(markdown goldmark.Markdown, text string) (string, error) {
	var rendered bytes.Buffer
	if err := markdown.Convert([]byte(text), &rendered); err != nil {
		return "", err
	}
	decoder := xml.NewDecoder(io.MultiReader(strings.NewReader("<body>"), &rendered, strings.NewReader("</body>")))
	decoder.Strict = false
	decoder.Entity = xml.HTMLEntity
	for name := range void {
		decoder.AutoClose = append(decoder.AutoClose, name)
	}
	var out strings.Builder
	// The end tag of each open element, "" for one that is not written.
	var open []string
	hasContent := false
	for {
		token, err := decoder.Token()
		if err == io.EOF {
			break
		} else if err != nil {
			return "", err
		}
		switch token := token.(type) {
		case xml.StartElement:
			name := strings.ToLower(token.Name.Local)
			kept := map[string]string{}
			for _, attribute := range token.Attr {
				kept[strings.ToLower(attribute.Name.Local)] = attribute.Value
			}
			if leftOut[name] || kept["class"] == "footnote-backref" {
				if err := decoder.Skip(); err != nil {
					return "", err
				}
				continue
			}
			written := elements[name] && (name != "a" || link.MatchString(kept["href"])) &&
				(name != "img" || picture.MatchString(kept["src"]))
			end := ""
			if written {
				if directed[name] && (len(open) == 1 || name == "li") {
					token.Attr = append(token.Attr, xml.Attr{Name: xml.Name{Local: "dir"}, Value: "auto"})
				}
				out.WriteString("<" + name)
				for _, attribute := range token.Attr {
					if key := strings.ToLower(attribute.Name.Local); attributes[key] {
						out.WriteString(" " + key + `="` + html.EscapeString(attribute.Value) + `"`)
					}
				}
				out.WriteString(">")
				if !void[name] {
					end = "</" + name + ">"
				}
				hasContent = hasContent || name == "img"
			}
			open = append(open, end)
		case xml.EndElement:
			out.WriteString(open[len(open)-1])
			open = open[:len(open)-1]
		case xml.CharData:
			hasContent = hasContent || trim(string(token)) != ""
			out.WriteString(html.EscapeString(string(token)))
		}
	}
	if !hasContent {
		return "", nil
	}
	return trim(out.String()), nil
}

// ==marked== text

type markNode struct{ ast.BaseInline }

var markKind = ast.NewNodeKind("Mark")

func (n *markNode) Kind() ast.NodeKind            { return markKind }
func (n *markNode) Dump(source []byte, level int) { ast.DumpHelper(n, source, level, nil, nil) }

type markParser struct{}

func (markParser) Trigger() []byte                                   { return []byte{'='} }
func (markParser) IsDelimiter(b byte) bool                           { return b == '=' }
func (markParser) CanOpenCloser(open, closer *parser.Delimiter) bool { return open.Char == closer.Char }
func (markParser) OnMatch(int) ast.Node                              { return &markNode{} }

func (p markParser) Parse(_ ast.Node, block text.Reader, context parser.Context) ast.Node {
	line, segment := block.PeekLine()
	node := parser.ScanDelimiter(line, block.PrecendingCharacter(), 2, p)
	if node == nil || node.OriginalLength != 2 {
		return nil
	}
	node.Segment = segment.WithStop(segment.Start + node.OriginalLength)
	block.Advance(node.OriginalLength)
	context.PushDelimiter(node)
	return node
}

type markRenderer struct{}

func (markRenderer) RegisterFuncs(register renderer.NodeRendererFuncRegisterer) {
	register.Register(markKind, func(out util.BufWriter, _ []byte, _ ast.Node, entering bool) (ast.WalkStatus, error) {
		if entering {
			out.WriteString("<mark>")
		} else {
			out.WriteString("</mark>")
		}
		return ast.WalkContinue, nil
	})
}

// A formula stays as it is written, by the rule of Obsidian: $a^2$ is one, the
// price of $5 and $6 is not.
var formula = regexp.MustCompile(`^(?:\$\$([^$]+)\$\$|\$([^\s$](?:[^$]*[^\s$])?)\$)`)

type mathParser struct{}

func (mathParser) Trigger() []byte { return []byte{'$'} }

func (mathParser) Parse(_ ast.Node, block text.Reader, _ parser.Context) ast.Node {
	line, start := block.Position()
	found := block.FindSubMatch(formula)
	if found == nil || found[1] == nil && unicode.IsDigit(rune(block.Peek())) {
		block.SetPosition(line, start)
		return nil
	}
	node := ast.NewString(bytes.TrimSpace(append(found[1], found[2]...)))
	node.SetRaw(true)
	return node
}
