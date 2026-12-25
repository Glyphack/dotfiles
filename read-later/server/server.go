package main

// The requests of the Kobo, always over TLS:
//
//	GET  /inbox         {"articles":[...]}: the Inbox as it is now.
//	                    304 without it when the ETag the Kobo sends is still right
//	POST /messages      a list of changes, applied before it answers
//	POST /pair          a Kobo asks to pair; only in the three minutes after `pair`
//	POST /pair/result   its proof, and then whether you typed its code
//
// Everything but pairing needs the secret of a paired Kobo.

import (
	"crypto/tls"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"regexp"
	"sync"
	"time"
)

const (
	// For HTTPS, and for the Kobo to find this computer (UDP).
	port = 7323
	// A paired Kobo sends all it has in one request.
	maxBytes     = 64_000_000
	maxPairBytes = 2000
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
		Handler:      s.handler(),
		TLSConfig:    &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
		ReadTimeout:  30 * time.Second,
		WriteTimeout: 60 * time.Second,
	}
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

func reply(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	io.WriteString(w, jsonOf(value))
}

func refuse(w http.ResponseWriter, status int, why string) {
	reply(w, status, map[string]string{"error": why})
}

func readJSON(w http.ResponseWriter, r *http.Request, limit int64, value any) error {
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, limit)).Decode(value) != nil {
		return badMessage("The body is too large or not what the server expects.")
	}
	return nil
}

// paired lets only a paired Kobo in, one request at a time.
func (s *server) paired(handle func(http.ResponseWriter, *http.Request) error) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !s.kobos.knows(r.Header.Get("Authorization")) {
			refuse(w, http.StatusUnauthorized, "This Kobo is not paired with this computer.")
			return
		}
		s.mu.Lock()
		defer s.mu.Unlock()
		err := handle(w, r)
		if err == nil {
			return
		}
		log.Printf("%s: %v", r.URL.Path, err)
		status := http.StatusInternalServerError
		if errors.As(err, new(badMessage)) {
			status = http.StatusBadRequest
		} else if errors.As(err, new(notDownloaded)) {
			status = http.StatusServiceUnavailable
		}
		refuse(w, status, err.Error())
	}
}

func (s *server) inbox(w http.ResponseWriter, r *http.Request) error {
	articles, err := s.reading.inbox()
	if err != nil {
		return err
	}
	answer := map[string][]article{"articles": articles}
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
	if err := s.reading.applyAll(messages); err != nil {
		return err
	}
	log.Printf("Wrote what the Kobo did, %d changes.", len(messages))
	reply(w, http.StatusOK, map[string]bool{"ok": true})
	return nil
}

func (s *server) pair(w http.ResponseWriter, r *http.Request) {
	var asked struct{ Name, Nonce string }
	if !s.pairing.isOpen() || readJSON(w, r, maxPairBytes, &asked) != nil {
		refuse(w, http.StatusForbidden, "Pairing is not open.")
		return
	}
	reply(w, http.StatusOK, map[string]string{"nonce": s.pairing.start(asked.Name, asked.Nonce)})
}

func (s *server) pairResult(w http.ResponseWriter, r *http.Request) {
	var asked struct{ Nonce, Proof string }
	err := readJSON(w, r, maxPairBytes, &asked)
	result, isWaiting := s.pairing.result(asked.Nonce, asked.Proof)
	switch {
	case err != nil || !isWaiting:
		refuse(w, http.StatusForbidden, "Pairing is not open.")
	case result == nil:
		reply(w, http.StatusAccepted, map[string]bool{"waiting": true})
	default:
		reply(w, http.StatusOK, result)
	}
}

var finder = regexp.MustCompile(`^\{"t":"reading_find","n":"([0-9a-f]{16})"\}$`)

// answerFinders tells a Kobo that calls out on the network who is here. The
// answer is a hint only: the certificate decides, on the connection that follows.
func (s *server) answerFinders() {
	socket, err := net.ListenUDP("udp4", &net.UDPAddr{Port: port})
	if err != nil {
		log.Printf("The Kobo cannot find this computer by itself, type the address there: %v", err)
		return
	}
	data := make([]byte, 200)
	for {
		size, from, _ := socket.ReadFrom(data)
		if asked := finder.FindSubmatch(data[:size]); asked != nil {
			open := s.pairing.isOpen()
			_, err := socket.WriteTo([]byte(jsonOf(map[string]any{
				"t": "reading_server", "n": string(asked[1]), "fp": s.pairing.fingerprint, "pair": open,
			})), from)
			if err != nil {
				log.Printf("A Kobo at %v looks for this computer, but the answer cannot go out. On a Mac, allow what started Cobble (Hammerspoon or the terminal) in System Settings, Privacy & Security, Local Network: %v", from, err)
			} else if open {
				log.Printf("A Kobo at %v looks for this computer: answered", from)
			}
		}
	}
}
