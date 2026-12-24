package main

// What must hold for anything that comes in, tried with random input:
//
//	go test -fuzz FuzzMessages -fuzztime 2m -parallel 2
//
// Without -fuzz only the examples below and those in testdata/fuzz run.

import (
	"encoding/json"
	"io"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"
)

const (
	byHand  = "Typed by hand in Obsidian."
	outside = "Not for the server."
)

// snapshot is every file of the vault with its text.
func (b *bench) snapshot() map[string]string {
	all := map[string]string{}
	filepath.WalkDir(b.vault, func(file string, entry fs.DirEntry, _ error) error {
		if !entry.IsDir() {
			name, _ := filepath.Rel(b.vault, file)
			all[name] = b.read(name)
		}
		return nil
	})
	return all
}

// articles are the texts of the articles, wherever they are.
func articles(files map[string]string) []string {
	var texts []string
	for name, text := range files {
		if strings.HasPrefix(name, "Reading/") && strings.Contains(text, "\nsource: ") {
			texts = append(texts, text)
		}
	}
	slices.Sort(texts)
	return texts
}

// A paired Kobo can add and change what it may, and nothing else: no article is
// lost or changed, nothing is written outside Reading and Clippings, and what
// you typed that the Kobo did not know stays.
func FuzzMessages(f *testing.F) {
	f.Add(jsonOf([]message{
		mark("lantern", "A note.", ""),
		change("unhighlight", map[string]any{"text": "set", "context": "The committee set a new date for the vote."}),
		change("article_note", map[string]any{"text": "About all of it.", "was": ""}),
		read(0.5, "2026-12-01T10:00:00Z"),
		change("move", map[string]any{"to": "archive"}),
		{Kind: "save_link", Body: map[string]any{"url": "https://example.com/c?utm_source=x"}},
		{Kind: "book_highlight", Body: map[string]any{"file": "../../a.epub", "title": "../Outside", "author": "Ann", "text": "word"}},
	}))
	f.Add(`[{"kind":"move","article":"https://example.com/b","body":{"to":"later"},"at":""}]`)
	f.Fuzz(func(t *testing.T, body string) {
		b := newBench(t)
		b.write("Outside.md", outside)
		b.write("Reading/Later/Article B.md", source("https://example.com/b", "Article B"))
		b.write(marksA, add(newHighlightsFile("highlights_of: "+articleA), highlight{Text: "set", Context: word.Context, Note: byHand}))
		before := b.snapshot()

		status := b.ask("POST", "/messages", body).Code
		if status != 200 && status != 400 {
			t.Fatalf("status %d", status)
		}
		after := b.snapshot()
		for name, text := range after {
			switch {
			case name == "Outside.md" && text == outside:
			case !strings.HasPrefix(name, "Reading/") && !strings.HasPrefix(name, "Clippings/"):
				t.Fatalf("wrote %s", name)
			case filepath.Base(name) == draftName:
				t.Fatalf("left %s", name)
			}
		}
		check(t, "the articles", articles(after), articles(before))
		if text, ok := after[progressFile]; ok && !json.Valid([]byte(text)) {
			t.Fatalf("progress.json: %q", text)
		}
		var messages []message
		json.Unmarshal([]byte(body), &messages)
		knew := slices.ContainsFunc(messages, func(m message) bool { return strings.Contains(jsonOf(m.Body), "by hand") })
		if !knew && !strings.Contains(after[marksA], byHand) {
			t.Fatalf("lost the note typed by hand:\n%s", after[marksA])
		}
	})
}

// Whoever is not paired gets nothing and changes nothing, and no request gets
// the secret of a pairing while nobody typed the code.
func FuzzStrangers(f *testing.F) {
	f.Add("POST", "/messages", "Bearer x", `[{"kind":"move","article":"https://example.com/a","body":{"to":"archive"}}]`)
	f.Add("GET", "/inbox", "", "")
	f.Add("POST", "/pair", "", `{"name":"Kobo","nonce":"n1"}`)
	f.Add("POST", "/pair/result", "", `{"nonce":"n1","proof":"00"}`)
	f.Fuzz(func(t *testing.T, method, path, authorization, body string) {
		b := newBench(t)
		if strings.Contains(authorization, b.secret) {
			t.Skip()
		}
		b.server.pairing.openUntil = time.Now().Add(time.Minute)
		b.server.pairing.start("Kobo", "n1")
		before, kobos := b.snapshot(), b.server.kobos
		hashes, _ := kobos.hashes()

		w := httptest.NewRecorder()
		b.server.handler().ServeHTTP(w, &http.Request{Method: method, URL: &url.URL{Path: path}, Proto: "HTTP/1.1",
			Header: http.Header{"Authorization": {authorization}}, Body: io.NopCloser(strings.NewReader(body))})
		if w.Code == 200 && path != "/pair" || strings.Contains(w.Body.String(), "secret") {
			t.Fatalf("%d %s", w.Code, w.Body)
		}
		check(t, "the vault", b.snapshot(), before)
		now, _ := kobos.hashes()
		check(t, "the paired Kobos", now, hashes)
	})
}

// Text from the Kobo stays in its own place in the highlights file: one entry,
// and the one that was there is as it was.
func FuzzSafeText(f *testing.F) {
	f.Add("lantern", "The sentence around the lantern.", "A note.\n\n***\n\n> another\n\nContext: of it")
	f.Add("> quoted\n***", "Context: x", "```js\ncode")
	f.Add("a <b> c", "", "<script>x</script>\n---\nhighlights_of: https://example.com/other")
	f.Fuzz(func(t *testing.T, text, context, note string) {
		m := change("highlight", map[string]any{"text": text, "context": context, "note": note})
		m.makeSafe()
		h := highlight{Text: trim(m.text("text")), Context: m.text("context"), Note: m.text("note")}
		if h.Text == "" {
			t.Skip()
		}
		again := change("highlight", map[string]any{"text": m.text("text"), "context": h.Context, "note": h.Note})
		again.makeSafe()
		check(t, "safe a second time", again.Body, m.Body)

		file := add(empty, sentence)
		known := parseHighlights(file)
		got := parseHighlights(add(file, h))
		if len(got.entries) != 2 || got.note != "" || got.entries[0].highlight != known.entries[0].highlight ||
			!same(got.entries[1].Text, h.Text) {
			t.Fatalf("%q\nbecame\n%s", h, add(file, h))
		}
		if !strings.HasPrefix(add(file, h), head) {
			t.Fatal("the properties changed")
		}
	})
}

// A highlights file can hold anything you typed. A new highlight goes behind
// it, and no change breaks on it.
func FuzzHighlightsFile(f *testing.F) {
	f.Add(add(empty, word, sentence, paragraphs), "lantern", "Around the lantern.", "A note.", "")
	f.Add("> a\n\nContext: b\n\n> c\n***\n```\n> d", "a", "b", "", "Mine.")
	f.Add("---\nhighlights_of: x\n---\n![[a.excalidraw]]\nnote\n***\r\n> a\r\n", "c", "", "n", "")
	f.Fuzz(func(t *testing.T, file, text, context, note, was string) {
		h := highlight{Text: trim(text), Context: context, Note: note}
		known := parseHighlights(file)
		removeHighlight(file, h, was)
		setArticleNote(file, note, was)
		added := addHighlight(file, h, was, findEntry)
		if h.Text != "" && findEntry(known.entries, h) == nil && !strings.HasPrefix(added, file) {
			t.Fatalf("%q\nbecame\n%q", file, added)
		}
	})
}

var (
	tag       = regexp.MustCompile(`<([a-zA-Z!?][^\s>]*)((?: [a-z]+="[^"<>]*")*)>`)
	attribute = regexp.MustCompile(` ([a-z]+)="([^"]*)"`)
)

// An article is only the elements and attributes that are allowed, with links
// and pictures of the web.
func FuzzHTML(f *testing.F) {
	f.Add("# Title\n\nText with ==a mark==, $a_1$ and [a link](https://example.com).\n\n<script>x</script>")
	f.Add("<a href=\"javascript:x\" onclick=x>a</a> <img src=x onerror=y> ![[note]] [[a|b]] %%c%%")
	f.Add("| a | b |\n|---|---|\n| 1 | 2 |\n\n- [ ] task\n\n> [!note] Callout\n\n[^1]: note")
	f.Fuzz(func(t *testing.T, markdown string) {
		out := htmlOf(markdown)
		rest := tag.ReplaceAllStringFunc(out, func(element string) string {
			parts := tag.FindStringSubmatch(element)
			if !elements[parts[1]] {
				t.Fatalf("element %q in %q", parts[1], out)
			}
			for _, a := range attribute.FindAllStringSubmatch(parts[2], -1) {
				wrong := !attributes[a[1]] || parts[1] == "a" && a[1] == "href" && !link.MatchString(a[2]) ||
					parts[1] == "img" && a[1] == "src" && !picture.MatchString(a[2])
				if wrong {
					t.Fatalf("attribute %q in %q", a[0], out)
				}
			}
			return ""
		})
		rest = regexp.MustCompile(`</[a-z0-9]+>`).ReplaceAllString(rest, "")
		if strings.ContainsAny(rest, "<>") {
			t.Fatalf("%q is left of %q", rest, out)
		}
	})
}
