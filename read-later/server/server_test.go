package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const (
	articleA = "https://example.com/a"
	marksA   = "Reading/Highlights/Article A-highlights.md"
)

// A server on a made up vault, with one article in the Inbox and one paired Kobo.
type bench struct {
	*testing.T
	vault  string
	server *server
	secret string
}

func newBench(t *testing.T) *bench {
	b := &bench{T: t, vault: t.TempDir()}
	b.write("Reading/Inbox/Article A.md", source(articleA, "Article A"))
	files, err := openFiles(b.vault)
	if err != nil {
		t.Fatal(err)
	}
	kobos := kobos(filepath.Join(t.TempDir(), "devices.json"))
	b.secret, _ = kobos.add("Kobo")
	b.server = &server{reading: reading{files}, kobos: kobos, pairing: &pairing{fingerprint: "f1", kobos: kobos}}
	return b
}

func source(url, title string) string {
	return "---\ntitle: \"" + title + "\"\nsource: \"" + url + "\"\nauthor:\n  - \"[[Ann Lee]]\"\nsite: Example\n---\nThe text of it.\n"
}

func (b *bench) write(file, text string) {
	b.Helper()
	file = filepath.Join(b.vault, file)
	os.MkdirAll(filepath.Dir(file), 0o755)
	if err := os.WriteFile(file, []byte(text), 0o644); err != nil {
		b.Fatal(err)
	}
}

// read is empty when there is no such file.
func (b *bench) read(file string) string {
	text, _ := os.ReadFile(filepath.Join(b.vault, file))
	return string(text)
}

func (b *bench) ask(method, path, body string, headers ...string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.Header.Set("Authorization", "Bearer "+b.secret)
	if headers != nil {
		r.Header.Set(headers[0], headers[1])
	}
	w := httptest.NewRecorder()
	b.server.handler().ServeHTTP(w, r)
	return w
}

func (b *bench) send(want int, messages ...message) {
	b.Helper()
	if w := b.ask("POST", "/messages", jsonOf(messages)); w.Code != want {
		b.Errorf("%d %s, want %d", w.Code, w.Body, want)
	}
}

func (b *bench) inbox() []article {
	b.Helper()
	w := b.ask("GET", "/inbox", "")
	var answer struct{ Articles []article }
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &answer) != nil {
		b.Fatalf("GET /inbox: %d %s", w.Code, w.Body)
	}
	return answer.Articles
}

func change(kind string, body map[string]any) message {
	return message{Kind: kind, Article: articleA, Body: body, At: "2026-12-01T10:00:00Z"}
}

func mark(text, note, was string) message {
	return change("highlight", map[string]any{"text": text, "context": "Around " + text + ".", "note": note, "was": was})
}

func read(value float64, at string) message {
	m := change("progress", map[string]any{"value": value})
	m.At = at
	return m
}

func TestInbox(t *testing.T) {
	b := newBench(t)
	b.write("Reading/Inbox/Video.md", source("https://www.youtube.com/watch?v=1", "Video"))
	b.write("Reading/Inbox/No source.md", "Just a note.")
	b.write("Reading/Later/Waits.md", source("https://example.com/waits", "Waits"))
	b.write(marksA, add("---\nhighlights_of: "+articleA+"\n---\n\nAll.\n\n***\n", word))
	b.write("Reading/progress.json", `{"`+articleA+`": {"progress": 0.4, "at": "2026-12-01T09:00:00.000Z"}}`)
	check(t, "the Inbox", b.inbox(), []article{{URL: articleA, Title: "Article A", Author: "Ann Lee", Site: "Example", Note: "All.",
		Highlights: []highlight{word}, Progress: 0.4, ProgressAt: "2026-12-01T09:00:00.000Z", HTML: `<p dir="auto">The text of it.</p>`}})
	etag := b.ask("GET", "/inbox", "").Header().Get("ETag")
	check(t, "the same Inbox", b.ask("GET", "/inbox", "", "If-None-Match", etag).Code, http.StatusNotModified)
	b.send(200, read(0.5, "2026-12-01T10:00:00Z"))
	check(t, "another one", b.ask("GET", "/inbox", "", "If-None-Match", etag).Code, http.StatusOK)
}

func TestHighlights(t *testing.T) {
	b := newBench(t)
	b.send(200, mark("lantern", "first", ""))
	check(t, "the file", b.read(marksA),
		"---\nhighlights_of: \""+articleA+"\"\narticle: \"[[Article A]]\"\n---\n\n***\n\n> lantern\n\nContext: Around lantern.\n\nfirst\n\n***\n")
	b.send(200, mark("lantern", "first", ""), mark("lantern", "second", "first"), mark("text", "", ""))
	// The answer was lost: all of it again.
	b.send(200, mark("lantern", "first", ""), mark("lantern", "second", "first"), mark("text", "", ""))
	check(t, "the highlights", texts(b.read(marksA)), []string{"lantern|second", "text|"})
	b.write(marksA, strings.Replace(b.read(marksA), "second", "typed in Obsidian", 1))
	b.send(200, change("unhighlight", map[string]any{"text": "lantern", "context": "Around lantern.", "was": "second"}))
	b.send(200, mark("lantern", "third", "second"), change("unhighlight", map[string]any{"text": "text", "context": "Around text."}))
	check(t, "a note the Kobo did not know", texts(b.read(marksA)), []string{"lantern|typed in Obsidian\n\nthird"})
	b.send(200, change("article_note", map[string]any{"text": "All.", "was": ""}))
	check(t, "the note about the article", b.inbox()[0].Note, "All.")
}

func TestBadMessages(t *testing.T) {
	b := newBench(t)
	b.send(400, mark("one", "", ""), change("move", map[string]any{"to": "nowhere"}), change("strange", nil), mark(" ", "", ""),
		message{Kind: "highlight", Article: "no address", Body: map[string]any{"text": "x"}}, mark("two", "", ""))
	check(t, "the others are there", texts(b.read(marksA)), []string{"one|", "two|"})
	check(t, "no list", b.ask("POST", "/messages", "{}").Code, http.StatusBadRequest)
	check(t, "too much", b.ask("POST", "/messages", strings.Repeat(" ", maxBytes+1)).Code, http.StatusRequestEntityTooLarge)
}

func TestProgress(t *testing.T) {
	b := newBench(t)
	at := func(url, value, at string) string {
		return "\t\"" + url + "\": {\n\t\t\"progress\": " + value + ",\n\t\t\"at\": \"" + at + "\"\n\t}"
	}
	other := at("https://b.com/?x=1&y=2", "0.1", "2026-12-01T09:00:00.000Z")
	b.write("Reading/progress.json", "{\n"+other+"\n}\n")
	b.send(200, read(0.123456, "2026-12-02T10:00:00Z"))
	b.send(200, read(0.9, "2026-12-01T10:00:00Z"))
	check(t, "the most recent one wins", b.read("Reading/progress.json"), "{\n"+other+",\n"+at(articleA, "0.1235", "2026-12-02T10:00:00.000Z")+"\n}\n")
	b.send(200, read(0.7, "2999-01-01T00:00:00Z"))
	when, _ := time.Parse(time.RFC3339, b.inbox()[0].ProgressAt)
	if b.inbox()[0].Progress != 0.7 || when.After(time.Now()) {
		t.Errorf("a clock that is ahead: %v", b.inbox()[0])
	}
}

func TestArchive(t *testing.T) {
	b := newBench(t)
	b.write("Reading/Archive/Article A.md", source("https://example.com/other", "Other"))
	b.send(200, mark("lantern", "", ""), read(1, "2026-12-01T10:00:00Z"), change("move", map[string]any{"to": "archive"}))
	check(t, "the note", b.read("Reading/Archive/Article A 1.md"), source(articleA, "Article A"))
	check(t, "the other one", b.read("Reading/Archive/Article A.md"), source("https://example.com/other", "Other"))
	check(t, "its highlights", texts(b.read(marksA)), []string{"lantern|"})
	check(t, "the Inbox", b.inbox(), []article{})
	b.send(200, change("move", map[string]any{"to": "archive"}), read(0.3, "2026-12-05T10:00:00Z"))
	check(t, "no position", b.read("Reading/progress.json"), "{}\n")
	b.send(200, message{Kind: "save_link", Body: map[string]any{"url": articleA + "?utm_source=x"}},
		message{Kind: "save_link", Body: map[string]any{"url": "https://example.com/new"}})
	check(t, "saved again", b.read("Reading/Later/Article A 1.md"), source(articleA, "Article A"))
	check(t, "a new link", b.read("Reading/Links.md"), "- [ ] https://example.com/new\n")
}

func TestBooks(t *testing.T) {
	b := newBench(t)
	book := func(text, note string) message {
		return message{Kind: "book_highlight", Body: map[string]any{"file": "walks.epub", "title": "../Walks", "author": "An Author", "text": text, "note": note}}
	}
	b.send(200, book("a passage", ""), book("a passage", "noted"))
	b.send(200, book("another", ""))
	check(t, "the file", b.read("Clippings/Walks.md"),
		"---\nbook: \"../Walks\"\nauthor: \"An Author\"\nfile: \"walks.epub\"\n---\n\n***\n\n> a passage\n\nnoted\n\n***\n\n> another\n\n***\n")
}

// Every file is written this way, also progress.json.
func TestEdit(t *testing.T) {
	b := newBench(t)
	b.write(progressFile, "old")
	open, err := os.Open(filepath.Join(b.vault, progressFile))
	if err != nil {
		t.Fatal(err)
	}
	defer open.Close()
	first := true
	b.server.reading.files.edit(progressFile, func(text string) string {
		if first {
			// Somebody saves the file in this very moment.
			first = false
			b.write(progressFile, "typed")
		}
		return text + " and new"
	})
	check(t, "both are there", b.read(progressFile), "typed and new")
	// Who had the file open still sees the whole old one: it was not written into.
	old := make([]byte, 100)
	size, _ := open.Read(old)
	check(t, "the file before", string(old[:size]), "typed")
	left, _ := filepath.Glob(filepath.Join(b.vault, "Reading/.*"))
	check(t, "nothing is left", len(left), 0)
	b.write("Reading/Inbox/"+draftStart+"x"+draftEnd, "half")
	openFiles(b.vault)
	check(t, "what a killed server left", b.read("Reading/Inbox/"+draftStart+"x"+draftEnd), "")
}

func TestOutside(t *testing.T) {
	b := newBench(t)
	outside := t.TempDir()
	os.WriteFile(filepath.Join(outside, "mine.md"), []byte("mine"), 0o644)
	os.Symlink(outside, filepath.Join(b.vault, "Reading/Highlights"))
	os.Symlink(filepath.Join(outside, "mine.md"), filepath.Join(b.vault, linksFile))
	b.send(500, mark("lantern", "", ""))
	b.send(500, message{Kind: "save_link", Body: map[string]any{"url": "https://example.com/new"}})
	names, _ := filepath.Glob(filepath.Join(outside, "*"))
	mine, _ := os.ReadFile(names[0])
	check(t, "outside the vault", []any{len(names), string(mine)}, []any{1, "mine"})
}

func TestICloud(t *testing.T) {
	b := newBench(t)
	b.write("Reading/Highlights/.Article A-highlights.md.icloud", "")
	b.send(503, mark("lantern", "", ""))
	check(t, "the Inbox", b.ask("GET", "/inbox", "").Code, http.StatusServiceUnavailable)
	check(t, "no second file", b.read(marksA), "")
	b.write("Reading/.progress.json.icloud", "")
	b.send(503, read(0.5, "2026-12-01T10:00:00Z"))
}

func TestOnlyPairedKobos(t *testing.T) {
	b := newBench(t)
	for _, header := range []string{"", "Bearer ", "Bearer " + strings.Repeat("0", 64)} {
		check(t, "the Inbox", b.ask("GET", "/inbox", "", "Authorization", header).Code, http.StatusUnauthorized)
		check(t, "messages", b.ask("POST", "/messages", "[]", "Authorization", header).Code, http.StatusUnauthorized)
	}
	if list, _ := os.ReadFile(string(b.server.kobos)); strings.Contains(string(list), b.secret) {
		t.Error("the secret is on this computer")
	}
	b.server.kobos.forget("Kobo")
	check(t, "forgotten", b.ask("GET", "/inbox", "").Code, http.StatusUnauthorized)
}

func TestPairing(t *testing.T) {
	const code = "ABCDEFGHJKMNPQRS"
	b := newBench(t)
	p := b.server.pairing
	// pair is one try of a Kobo that saw a certificate, and what is typed for it.
	pair := func(n, fingerprint string, lines ...string) (int, paired, *pairRequest) {
		nonce := strings.Repeat(n, 32)
		w := b.ask("POST", "/pair", jsonOf(map[string]string{"name": "New\nKobo", "nonce": nonce}))
		if w.Code != 200 {
			return w.Code, paired{}, nil
		}
		started := &pairRequest{koboNonce: nonce}
		var answer struct{ Nonce string }
		json.Unmarshal(w.Body.Bytes(), &answer)
		started.serverNonce = answer.Nonce
		result := jsonOf(map[string]string{"nonce": nonce, "proof": proofOf("kobo", code, fingerprint, started)})
		check(t, "waits", b.ask("POST", "/pair/result", result).Code, http.StatusAccepted)
		for _, line := range lines {
			p.answer(p.asking(), line)
		}
		w = b.ask("POST", "/pair/result", result)
		var got paired
		json.Unmarshal(w.Body.Bytes(), &got)
		return w.Code, got, started
	}
	status, _, _ := pair("1", "f1", code)
	check(t, "closed", status, http.StatusForbidden)
	p.open()
	status, got, started := pair("2", "f1", "0000 0000 0000 0000", "abcd-efgh jkmn pqrs")
	check(t, "paired", []any{status, got.Proof}, []any{200, proofOf("server", code, "f1", started)})
	b.secret = got.Secret
	check(t, "its secret", b.ask("GET", "/inbox", "").Code, 200)
	status, _, _ = pair("3", "f1", code)
	check(t, "closed after one Kobo", status, http.StatusForbidden)
	p.open()
	// Somebody in between: the Kobo saw another certificate.
	status, _, _ = pair("4", "f2", code, code, code)
	check(t, "another certificate", status, http.StatusForbidden)
	pair("5", "f1", "")
	pair("6", "f1", "")
	check(t, "closed after three failures", p.isOpen(), false)
	list, _ := b.server.kobos.list()
	check(t, "the Kobos", len(list), 2)
	check(t, "a clean name", list[1].Name, "NewKobo")
}
