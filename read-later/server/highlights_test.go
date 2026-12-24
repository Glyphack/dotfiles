package main

import (
	"reflect"
	"strings"
	"testing"
)

// The files that Dots reads and writes, from its own tests.
const head = "---\nhighlights_of: https://example.com/article\narticle: \"[[Title]]\"\n---\n"

var (
	empty      = newHighlightsFile("highlights_of: https://example.com/article\narticle: \"[[Title]]\"")
	word       = highlight{Text: "set", Context: "The committee set a new date for the vote."}
	sentence   = highlight{Text: "A whole sentence.", Note: "Mine."}
	paragraphs = highlight{Text: "First one.\n\nSecond one."}
)

func add(file string, highlights ...highlight) string {
	for _, h := range highlights {
		file = addHighlight(file, h, nil, findEntry)
	}
	return file
}

func texts(file string) []string {
	var all []string
	for _, e := range parseHighlights(file).entries {
		all = append(all, e.Text+"|"+e.Note)
	}
	return all
}

func check(t *testing.T, what string, got, want any) {
	t.Helper()
	if !reflect.DeepEqual(got, want) {
		t.Errorf("%s:\n got %q\nwant %q", what, got, want)
	}
}

func TestHighlightsFile(t *testing.T) {
	file := add(empty, word, sentence, paragraphs)
	check(t, "the file", file, head+`
***

> set

Context: The committee set a new date for the vote.

***

> A whole sentence.

Mine.

***

> First one.
>
> Second one.

***
`)
	check(t, "the same again", add(file, word, highlight{Text: " set\n"}, sentence, paragraphs), file)
	check(t, "the same word elsewhere", texts(add(empty, word, highlight{Text: "set", Context: "A set of rules."})), []string{"set|", "set|"})
	noted := setArticleNote(file, "About it all.", nil)
	check(t, "a note about the article", noted, strings.Replace(file, "---\n\n***", "---\n\nAbout it all.\n\n***", 1))
	check(t, "one that was not known stays", parseHighlights(setArticleNote(noted, "More.", []string{"x"})).note, "About it all.\n\nMore.")
	check(t, "a *** in a note", texts(add(empty, highlight{Text: "a", Note: "b\n***\nc"})), []string{"a|b\n* * *\nc"})
	check(t, "quotes in a note, and a *** that is missing", texts(head+"\nMine\n\n> quoted\n\n***\n\n> one\n\nnote\n\n> more\n\n> set\n\nContext: They set it."),
		[]string{"one|note\n\n> more", "set|"})
}

func TestRemoveHighlight(t *testing.T) {
	check(t, "one", removeHighlight(add(empty, word, paragraphs), word, nil), add(empty, paragraphs))
	check(t, "the last", removeHighlight(add(empty, sentence), sentence, []string{"Mine."}), empty)
	file := add(empty, word, sentence)
	check(t, "a note that was not known", removeHighlight(file, sentence, []string{"Old."}), file)
	check(t, "another place with the same word", removeHighlight(file, highlight{Text: "set"}, nil), file)
}

func TestTypedByHandStays(t *testing.T) {
	typed := head + "\n\n  My  thoughts\t\n\n> quoted\n***\n> set\nright under it  \n\n- a\n   - b\n\n\n***\nloose text\n\n\n> A whole sentence.\n\n\n\n![[drawing.excalidraw]]\n\n#tag   \n"
	added := add(typed, paragraphs)
	changed := add(added, highlight{Text: paragraphs.Text, Note: "New."})
	if !strings.HasPrefix(added, typed) || !strings.HasPrefix(removeHighlight(added, paragraphs, nil), typed) {
		t.Error("something typed by hand changed")
	}
	check(t, "only the note", strings.Replace(changed, "\n\nNew.", "", 1), added)
	drawn := head + "\n![[A.excalidraw|400]]\n\n***\n"
	check(t, "a drawing", setArticleNote(add(drawn, word), "Mine.", nil),
		head+"\n![[A.excalidraw|400]]\n\nMine.\n\n***\n\n> set\n\nContext: "+word.Context+"\n\n***\n")
}

func TestMergeNote(t *testing.T) {
	for _, c := range [][4]string{
		{"old", "new", "old", "new"},
		{"", "new", "x", "new"},
		{"one", "one two", "x", "one two"},
		{"one two", "one", "x", "one two"},
		{"mine", "theirs", "other", "mine\n\ntheirs"},
		{"old", "", "old", ""},
		{"mine", "", "old", "mine"},
	} {
		once := mergeNote(c[0], c[1], c[2:3])
		check(t, "a note", once, c[3])
		check(t, "again", mergeNote(once, c[1], c[2:3]), c[3])
	}
}

func TestSafeText(t *testing.T) {
	for text, want := range map[string]string{
		"<b>a</b><<i>":                          `\<b>a\</b><\<i>`,
		"***\nContext: x\n```js":                "\\*\\*\\*\n\\Context: x\n```js\n```",
		"a\x00b\x1bc\u2028d\r\ne":               "a b c d\ne",
		"[a](obsidian://new) [b](https://b.c)":  `[a]\(obsidian://new) [b](https://b.c)`,
		"[d]: file:///etc":                      `\[d]: file:///etc`,
		"```dataviewjs\nx\n```\n`$= a` <% b %>": "```\nx\n```\n`\u200b$= a` <\u200b% b %>",
	} {
		check(t, text, safeNote(text), want)
		check(t, "twice", safeNote(want), want)
	}
	check(t, "a quote", safeArticleNote("> a"), `\> a`)
	check(t, "a passage", safePassage("a <b> c"), "a <b> c")
	check(t, "a file name", fileNameOf(safeName("../../.Out\nside: \"x\"")), "Out side x")
}

func TestLinks(t *testing.T) {
	for address, want := range map[string]string{
		"https://a.com/x?id=5&utm_source=b&page=2#part": "https://a.com/x?id=5&page=2#part",
		"https://a.com/x?gclid=1#:~:text=words":         "https://a.com/x",
		"https://youtu.be/abc?si=xyz&t=10":              "https://youtu.be/abc?t=10",
		"https://a.com/x?si=1#fbclid=1?utm_source=x":    "https://a.com/x?si=1#fbclid=1?utm_source=x",
	} {
		check(t, address, cleanURL(address), want)
	}
	check(t, "in a text", urlsIn("(see https://a.com/x). [b](https://a.com/x_(y)) javascript:x http://"), []string{"https://a.com/x", "https://a.com/x_(y)"})
	list := addLink("Mine", "https://a.com/x?utm_source=b")
	check(t, "a clean link", list, "Mine\n- [ ] https://a.com/x\n")
	check(t, "once", addLink(list, "https://a.com/x?fbclid=1"), list)
}
