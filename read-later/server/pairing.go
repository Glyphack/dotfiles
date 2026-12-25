package main

// Pairing, as kobo-draw does it: the Kobo makes a code and shows it, you type it
// here. Both sides prove that they know the code with an HMAC over the
// certificate the Kobo saw and a random value of each side. Somebody in between
// has another certificate, so the proofs do not match, and the code itself never
// travels.

import (
	"bufio"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"strings"
	"sync"
	"time"
)

// Pairing takes requests this long after you asked for it.
const openFor = 3 * time.Minute

type pairing struct {
	fingerprint string
	kobos       kobos

	mu        sync.Mutex
	openUntil time.Time
	// The Kobo that asked last.
	request *pairRequest
}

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

func proofOf(role, code, fingerprint string, r *pairRequest) string {
	mac := hmac.New(sha256.New, []byte(code))
	// The plugin on the Kobo has the same words, so they stay as they are.
	fmt.Fprintf(mac, "read-later pair %s\n%s\n%s\n%s", role, fingerprint, r.koboNonce, r.serverNonce)
	return hex.EncodeToString(mac.Sum(nil))
}

func (p *pairing) isOpen() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return time.Now().Before(p.openUntil)
}

// start returns the server's random value.
func (p *pairing) start(name, koboNonce string) string {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.request = &pairRequest{name: name, koboNonce: koboNonce, serverNonce: randomHex(16)}
	return p.request.serverNonce
}

// result takes the Kobo's proof, again and again until you typed the code. It is
// nil while the Kobo has to wait, and false when it does not pair any more.
func (p *pairing) result(koboNonce, proof string) (*paired, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	r := p.request
	if r == nil || r.koboNonce != koboNonce || r.result == nil && !time.Now().Before(p.openUntil) {
		return nil, false
	}
	if r.proof == "" {
		r.proof = proof
		fmt.Printf("%q asks to pair. Type the code it shows:\n", r.name)
	}
	if r.result != nil {
		p.request = nil
	}
	return r.result, true
}

// answer checks the code you typed and says how that went.
func (p *pairing) answer(line string) string {
	p.mu.Lock()
	defer p.mu.Unlock()
	r := p.request
	if !time.Now().Before(p.openUntil) {
		return "Pairing is closed. Start again with: cobble pair"
	} else if r == nil || r.proof == "" {
		return "No Kobo asks to pair yet."
	}
	code := strings.ToUpper(strings.ReplaceAll(line, " ", ""))
	if !hmac.Equal([]byte(proofOf("kobo", code, p.fingerprint, r)), []byte(r.proof)) {
		return "That is not the code. Type it once more:"
	}
	secret, err := p.kobos.add()
	if err != nil {
		return err.Error()
	}
	name, _ := os.Hostname()
	r.result = &paired{Proof: proofOf("server", code, p.fingerprint, r), Secret: secret, Name: name}
	p.openUntil = time.Time{}
	return "Paired. The Kobo can sync now."
}

func (p *pairing) dialog(in io.Reader) {
	fmt.Println("Pairing is open for three minutes. On the Kobo: Read later, Settings, Pair with your computer.")
	for lines := bufio.NewScanner(in); lines.Scan(); {
		fmt.Println(p.answer(lines.Text()))
	}
}
