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
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	// For HTTPS, and for the Kobo to find this computer (UDP).
	port = 7323
	// A paired Kobo sends all it has in one request.
	maxBytes     = 64_000_000
	maxPairBytes = 2000
	// Pairing takes requests this long after you asked for it.
	openFor = 3 * time.Minute
)

type server struct {
	vault *vault
	// Two requests never work on the same files.
	files       sync.Mutex
	kobos       kobos
	fingerprint string

	// For what comes after it.
	pairing   sync.Mutex
	openUntil time.Time
	// The Kobo that asked last.
	request *pairRequest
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
		s.files.Lock()
		defer s.files.Unlock()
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
	articles, err := s.vault.inbox()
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
	if err := s.vault.applyAll(messages); err != nil {
		return err
	}
	log.Printf("Wrote what the Kobo did, %d changes.", len(messages))
	reply(w, http.StatusOK, map[string]bool{"ok": true})
	return nil
}

// answerFinders tells a Kobo that calls out on the network who is here. The
// answer is a hint only: the certificate decides, on the connection that follows.
func (s *server) answerFinders() {
	socket, err := net.ListenUDP("udp4", &net.UDPAddr{Port: port})
	if err != nil {
		log.Printf("The Kobo cannot find this computer by itself, type the address there: %v", err)
		return
	}
	finder := regexp.MustCompile(`^\{"t":"reading_find","n":"([0-9a-f]{16})"\}$`)
	data := make([]byte, 200)
	for {
		size, from, _ := socket.ReadFrom(data)
		asked := finder.FindSubmatch(data[:size])
		if asked == nil {
			continue
		}
		s.pairing.Lock()
		open := s.isOpen()
		s.pairing.Unlock()
		_, err := socket.WriteTo([]byte(jsonOf(map[string]any{
			"t": "reading_server", "n": string(asked[1]), "fp": s.fingerprint, "pair": open,
		})), from)
		if err != nil {
			log.Printf("A Kobo at %v looks for this computer, but the answer cannot go out. On a Mac, allow what started Cobble (Hammerspoon or the terminal) in System Settings, Privacy & Security, Local Network: %v", from, err)
		} else if open {
			log.Printf("A Kobo at %v looks for this computer: answered", from)
		}
	}
}

// Pairing, as kobo-draw does it: the Kobo makes a code and shows it, you type it
// here. Both sides prove that they know the code with an HMAC over the
// certificate the Kobo saw and a random value of each side. Somebody in between
// has another certificate, so the proofs do not match, and the code itself never
// travels.

type pairRequest struct {
	name        string
	koboNonce   string
	serverNonce string
	proof       string
	// What the Kobo gets once you typed its code.
	result *paired
}

type paired struct {
	Proof  string `json:"proof"`
	Secret string `json:"secret"`
	// What the Kobo calls this computer.
	Name string `json:"name"`
}

func (s *server) isOpen() bool {
	return time.Now().Before(s.openUntil)
}

func (s *server) pair(w http.ResponseWriter, r *http.Request) {
	var asked struct{ Name, Nonce string }
	err := readJSON(w, r, maxPairBytes, &asked)
	s.pairing.Lock()
	defer s.pairing.Unlock()
	if err != nil || !s.isOpen() {
		refuse(w, http.StatusForbidden, "Pairing is not open.")
		return
	}
	s.request = &pairRequest{name: asked.Name, koboNonce: asked.Nonce, serverNonce: randomHex(16)}
	reply(w, http.StatusOK, map[string]string{"nonce": s.request.serverNonce})
}

// pairResult takes the Kobo's proof, again and again until you typed the code.
func (s *server) pairResult(w http.ResponseWriter, r *http.Request) {
	var asked struct{ Nonce, Proof string }
	err := readJSON(w, r, maxPairBytes, &asked)
	s.pairing.Lock()
	defer s.pairing.Unlock()
	q := s.request
	if err != nil || q == nil || q.koboNonce != asked.Nonce || q.result == nil && !s.isOpen() {
		refuse(w, http.StatusForbidden, "Pairing is not open.")
		return
	}
	if q.proof == "" {
		q.proof = asked.Proof
		fmt.Printf("%q asks to pair. Type the code it shows:\n", q.name)
	}
	if q.result == nil {
		reply(w, http.StatusAccepted, map[string]bool{"waiting": true})
		return
	}
	s.request = nil
	reply(w, http.StatusOK, q.result)
}

func (s *server) pairDialog() {
	fmt.Println("Pairing is open for three minutes. On the Kobo: Read later, Settings, Pair with your computer.")
	for lines := bufio.NewScanner(os.Stdin); lines.Scan(); {
		fmt.Println(s.pairAnswer(lines.Text()))
	}
}

// pairAnswer checks the code you typed and says how that went.
func (s *server) pairAnswer(line string) string {
	s.pairing.Lock()
	defer s.pairing.Unlock()
	q := s.request
	if !s.isOpen() {
		return "Pairing is closed. Start again with: cobble pair"
	} else if q == nil || q.proof == "" {
		return "No Kobo asks to pair yet."
	}
	code := strings.ToUpper(strings.ReplaceAll(line, " ", ""))
	if !hmac.Equal([]byte(proofOf("kobo", code, s.fingerprint, q)), []byte(q.proof)) {
		return "That is not the code. Type it once more:"
	}
	secret, err := s.kobos.add()
	if err != nil {
		return err.Error()
	}
	name, _ := os.Hostname()
	q.result = &paired{Proof: proofOf("server", code, s.fingerprint, q), Secret: secret, Name: name}
	s.openUntil = time.Time{}
	return "Paired. The Kobo can sync now."
}

func proofOf(role, code, fingerprint string, q *pairRequest) string {
	mac := hmac.New(sha256.New, []byte(code))
	// The plugin on the Kobo has the same words, so they stay as they are.
	fmt.Fprintf(mac, "read-later pair %s\n%s\n%s\n%s", role, fingerprint, q.koboNonce, q.serverNonce)
	return hex.EncodeToString(mac.Sum(nil))
}

// Who may ask: the certificate of this computer and the secrets of the paired
// Kobos. Both are in a folder that only you can read, not in the vault and not in
// git.

// identityIn is the certificate of this computer and its fingerprint, which the
// Kobo keeps: it talks to nobody else. Made once. A new one means pairing again.
func identityIn(folder string) (tls.Certificate, string, error) {
	file := filepath.Join(folder, "identity.pem")
	if _, err := os.Stat(file); errors.Is(err, fs.ErrNotExist) {
		if err := makeIdentity(file); err != nil {
			return tls.Certificate{}, "", err
		}
	}
	cert, err := tls.LoadX509KeyPair(file, file)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	return cert, sha256Hex(cert.Certificate[0]), nil
}

func makeIdentity(file string) error {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	keyBytes, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return err
	}
	template := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "cobble"},
		NotBefore:    time.Now().AddDate(0, 0, -1),
		NotAfter:     time.Now().AddDate(50, 0, 0),
	}
	cert, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return err
	}
	text := append(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyBytes}),
		pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: cert})...)
	return os.WriteFile(file, text, 0o600)
}

// kobos is the file with the SHA-256 of the secret of each paired Kobo. The
// secrets themselves are only on the Kobos. Without the file none is paired.
type kobos string

func (file kobos) hashes() ([]string, error) {
	data, err := os.ReadFile(string(file))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	var hashes []string
	err = json.Unmarshal(data, &hashes)
	return hashes, err
}

// add returns the secret of a new Kobo.
func (file kobos) add() (string, error) {
	hashes, err := file.hashes()
	if err != nil {
		return "", err
	}
	secret := randomHex(32)
	hashes = append(hashes, sha256Hex([]byte(secret)))
	return secret, os.WriteFile(string(file), []byte(jsonOf(hashes)), 0o600)
}

// knows says whether this is the Authorization header of a paired Kobo.
func (file kobos) knows(authorization string) bool {
	hashes, _ := file.hashes()
	hash := sha256Hex([]byte(strings.TrimPrefix(authorization, "Bearer ")))
	known := 0
	for _, each := range hashes {
		known |= subtle.ConstantTimeCompare([]byte(hash), []byte(each))
	}
	return known == 1
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func randomHex(bytes int) string {
	data := make([]byte, bytes)
	rand.Read(data)
	return hex.EncodeToString(data)
}
