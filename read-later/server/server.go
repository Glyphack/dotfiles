package main

import (
	"crypto/tls"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	// For HTTPS, and for the Kobo to find this computer (UDP).
	port = 7323
	// The Kobo sends at most 1.8 MB at a time.
	maxBytes     = 2_000_000
	maxPairBytes = 2000
	// The answers to Kobos that look for this computer, in ten seconds.
	maxFound = 40
)

type server struct {
	reading reading
	kobos   kobos
	pairing *pairing
	// Two requests never work on the same files.
	mu sync.Mutex
}

func (s *server) serve(listener net.Listener, cert tls.Certificate) error {
	web := http.Server{
		// Only HTTP/1.1, which is what the Kobo speaks.
		TLSNextProto:      map[string]func(*http.Server, *tls.Conn, http.Handler){},
		Handler:           s.handler(),
		TLSConfig:         &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
		MaxHeaderBytes:    16 << 10,
		// It would log every browser and scanner that comes by.
		ErrorLog: log.New(io.Discard, "", 0),
	}
	web.SetKeepAlivesEnabled(false)
	return web.ServeTLS(listener, "", "")
}

func (s *server) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /pair", s.pair)
	mux.HandleFunc("POST /pair/result", s.pairResult)
	mux.HandleFunc("GET /inbox", s.paired(s.inbox))
	mux.HandleFunc("POST /messages", s.paired(s.messages))
	return mux
}

// problem is the answer when something is wrong.
type problem struct {
	Error  string `json:"error"`
	Reason string `json:"reason,omitempty"`
}

func reply(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	io.WriteString(w, jsonOf(value))
}

// fail answers with what is wrong, and says in the terminal what you can do
// something about. Never what was sent.
func fail(w http.ResponseWriter, r *http.Request, err error) {
	status := http.StatusInternalServerError
	var tooLarge *http.MaxBytesError
	var bad badMessage
	var elsewhere notDownloaded
	switch {
	case errors.As(err, &tooLarge):
		status, err = http.StatusRequestEntityTooLarge, errors.New("This is too large.")
	case errors.As(err, &bad):
		status = http.StatusBadRequest
	case errors.As(err, &elsewhere):
		status = http.StatusServiceUnavailable
	}
	log.Printf("%s: %v", r.URL.Path, err)
	if status == http.StatusInternalServerError {
		err = errors.New("Something went wrong in the server. Its window says what.")
	}
	reply(w, status, problem{Error: err.Error()})
}

func readJSON(w http.ResponseWriter, r *http.Request, limit int64, value any) error {
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
	if err == nil && json.Unmarshal(data, value) != nil {
		err = badMessage("The body is not what the server expects.")
	}
	return err
}

// paired lets only a paired Kobo in, one request at a time.
func (s *server) paired(handle func(http.ResponseWriter, *http.Request) error) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		known, err := s.kobos.knows(r.Header.Get("Authorization"))
		if err == nil && !known {
			reply(w, http.StatusUnauthorized, problem{Error: "This Kobo is not paired with this computer."})
			return
		}
		if err == nil {
			err = handle(w, r)
		}
		if err != nil {
			fail(w, r, err)
		}
	}
}

func (s *server) inbox(w http.ResponseWriter, r *http.Request) error {
	s.mu.Lock()
	articles, err := s.reading.inbox()
	s.mu.Unlock()
	if err != nil {
		return err
	}
	answer := struct {
		Waiting  []string  `json:"waiting"`
		Articles []article `json:"articles"`
	}{[]string{}, articles}
	etag := `"` + sha256Hex([]byte(jsonOf(answer))) + `"`
	w.Header().Set("ETag", etag)
	if r.Header.Get("If-None-Match") == etag {
		w.WriteHeader(http.StatusNotModified)
		return nil
	}
	log.Printf("Sent the Inbox, %d articles.", len(articles))
	reply(w, http.StatusOK, answer)
	return nil
}

func (s *server) messages(w http.ResponseWriter, r *http.Request) error {
	var messages []message
	if err := readJSON(w, r, maxBytes, &messages); err != nil {
		return err
	}
	s.mu.Lock()
	err := s.reading.applyAll(messages)
	s.mu.Unlock()
	if err != nil {
		return err
	}
	log.Printf("Wrote what the Kobo did, %d changes.", len(messages))
	reply(w, http.StatusOK, map[string]bool{"ok": true})
	return nil
}

func (s *server) pair(w http.ResponseWriter, r *http.Request) {
	var asked struct{ Name, Nonce string }
	if err := readJSON(w, r, maxPairBytes, &asked); err != nil {
		fail(w, r, err)
		return
	}
	nonce, err := s.pairing.start(asked.Name, asked.Nonce)
	if err != nil {
		refuse(w, err)
		return
	}
	reply(w, http.StatusOK, map[string]string{"nonce": nonce})
}

func (s *server) pairResult(w http.ResponseWriter, r *http.Request) {
	var asked struct{ Nonce, Proof string }
	if err := readJSON(w, r, maxPairBytes, &asked); err != nil {
		fail(w, r, err)
		return
	}
	switch result, err := s.pairing.result(asked.Nonce, asked.Proof); {
	case err != nil:
		refuse(w, err)
	case result == nil:
		reply(w, http.StatusAccepted, map[string]bool{"waiting": true})
	default:
		reply(w, http.StatusOK, struct {
			paired
			Name string `json:"name"`
		}{*result, computerName()})
	}
}

func refuse(w http.ResponseWriter, why error) {
	reason, _ := why.(refused)
	reply(w, http.StatusForbidden, problem{Error: why.Error(), Reason: string(reason)})
}

func computerName() string {
	name, _ := os.Hostname()
	return cleanName(strings.TrimSuffix(name, ".local"))
}

var finder = regexp.MustCompile(`^\{"t":"reading_find","n":"([0-9a-f]{16})"\}$`)

// answerFinders tells a Kobo that calls out on the network who is here. The
// answer is a hint only: the certificate decides, on the connection that follows.
func (s *server) answerFinders() {
	socket, err := net.ListenPacket("udp4", (&net.UDPAddr{Port: port}).String())
	if err != nil {
		log.Printf("The Kobo cannot find this computer by itself, type the address there: %v", err)
		return
	}
	data := make([]byte, 200)
	var since time.Time
	count := 0
	for {
		size, from, err := socket.ReadFrom(data)
		if err != nil {
			time.Sleep(10 * time.Millisecond)
			continue
		}
		if time.Since(since) > 10*time.Second {
			since, count = time.Now(), 0
		}
		// A lower port is no Kobo, but somebody who wants the answer to go elsewhere.
		asked := finder.FindSubmatch(data[:size])
		if asked == nil || from.(*net.UDPAddr).Port < 1024 || count >= maxFound {
			continue
		}
		count++
		socket.WriteTo([]byte(jsonOf(map[string]any{
			"t": "reading_server", "n": string(asked[1]), "fp": s.pairing.fingerprint, "pair": s.pairing.isOpen(),
		})), from)
	}
}
