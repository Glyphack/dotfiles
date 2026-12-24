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
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	// Pairing takes requests this long after you asked for it.
	openFor = 3 * time.Minute
	// Wrong codes for one request, and failed requests before pairing closes.
	maxTries = 3
	// A Kobo that waits for the code asks every two seconds. After this long
	// without, it has gone.
	quietFor = 8 * time.Second
)

// refused is why a pairing request is refused. The Kobo shows a text for each.
type refused string

func (why refused) Error() string { return "Pairing: " + string(why) + "." }

const (
	closed    refused = "closed"
	busy      refused = "busy"
	wrongCode refused = "wrong_code"
	declined  refused = "declined"
	unknown   refused = "unknown"
)

type pairing struct {
	fingerprint string
	kobos       kobos

	mu        sync.Mutex
	openUntil time.Time
	failures  int
	request   *pairRequest
}

// pairRequest is the Kobo that asks to pair. One at a time.
type pairRequest struct {
	name        string
	koboNonce   string
	serverNonce string
	proof       string
	tries       int
	// When the Kobo last asked.
	seen time.Time
	// How it ended: why not, or what the Kobo gets.
	refused error
	result  *paired
}

type paired struct {
	Proof  string `json:"proof"`
	Secret string `json:"secret"`
}

var (
	codeForm = regexp.MustCompile(`^[0-9A-HJKMNP-TV-Z]{16}$`)
	nonce    = regexp.MustCompile(`^[0-9a-f]{32}$`)
	typed    = strings.NewReplacer(" ", "", "-", "", "I", "1", "L", "1", "O", "0")
)

func proofOf(role, code, fingerprint string, r *pairRequest) string {
	mac := hmac.New(sha256.New, []byte(code))
	fmt.Fprintf(mac, "read-later pair %s\n%s\n%s\n%s", role, fingerprint, r.koboNonce, r.serverNonce)
	return hex.EncodeToString(mac.Sum(nil))
}

func (p *pairing) open() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.openUntil = time.Now().Add(openFor)
}

func (p *pairing) isOpen() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return time.Now().Before(p.openUntil)
}

// What the Kobo asks. Outside the three minutes nothing is answered.

// start returns the server's random value.
func (p *pairing) start(name, koboNonce string) (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	switch r := p.request; {
	case !time.Now().Before(p.openUntil):
		return "", closed
	case r != nil && r.refused == nil && time.Since(r.seen) < quietFor:
		return "", busy
	case !nonce.MatchString(koboNonce):
		return "", unknown
	}
	p.request = &pairRequest{name: cleanName(name), koboNonce: koboNonce, serverNonce: randomHex(16), seen: time.Now()}
	return p.request.serverNonce, nil
}

// result takes the Kobo's proof, again and again until you typed the code. It is
// nil while the Kobo has to wait.
func (p *pairing) result(koboNonce, proof string) (*paired, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	r := p.request
	switch {
	case r != nil && r.koboNonce == koboNonce && r.refused != nil:
		return nil, r.refused
	case !time.Now().Before(p.openUntil):
		return nil, closed
	case r == nil || r.koboNonce != koboNonce || proof == "":
		return nil, unknown
	}
	r.seen = time.Now()
	if r.proof == "" {
		r.proof = proof
	}
	if r.result != nil {
		p.openUntil, p.request = time.Time{}, nil
	}
	return r.result, nil
}

// What you type

// asking is the Kobo that waits for its code, nil when there is none.
func (p *pairing) asking() *pairRequest {
	p.mu.Lock()
	defer p.mu.Unlock()
	if r := p.request; r != nil && r.proof != "" && r.result == nil && r.refused == nil && time.Now().Before(p.openUntil) {
		return r
	}
	return nil
}

// answer checks the code you typed for this Kobo, and says how that went. An
// empty line says no.
func (p *pairing) answer(r *pairRequest, line string) (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	code := typed.Replace(strings.ToUpper(strings.TrimSpace(line)))
	if code != "" {
		expected := proofOf("kobo", code, p.fingerprint, r)
		if codeForm.MatchString(code) && hmac.Equal([]byte(expected), []byte(r.proof)) {
			secret, err := p.kobos.add(r.name)
			if err != nil {
				return "", err
			}
			r.result = &paired{Proof: proofOf("server", code, p.fingerprint, r), Secret: secret}
			return "Paired. The Kobo can sync now.", nil
		}
		if r.tries++; r.tries < maxTries {
			return "That is not the code. Type it once more:", nil
		}
	}
	r.refused = declined
	if code != "" {
		r.refused = wrongCode
	}
	if p.failures++; p.failures >= maxTries {
		p.openUntil = time.Time{}
	}
	return "Not paired. To try again, start again on the Kobo.", nil
}

// dialog opens pairing and asks for the code of the Kobo that comes. It ends when
// a Kobo has its secret or pairing is closed.
func (p *pairing) dialog(in io.Reader, out io.Writer) error {
	lines := make(chan string)
	go func() {
		scanner := bufio.NewScanner(in)
		for scanner.Scan() {
			lines <- scanner.Text()
		}
	}()
	p.open()
	fmt.Fprintln(out, "Pairing is open for three minutes. On the Kobo: Read later, Settings, Pair with your computer.")
	var asked *pairRequest
	for p.isOpen() {
		r := p.asking()
		if r != nil && r != asked {
			fmt.Fprintf(out, "%q asks to pair. Type the code it shows, or press Enter to say no:\n", r.name)
		}
		asked = r
		select {
		case line := <-lines:
			if r == nil {
				continue
			}
			said, err := p.answer(r, line)
			if err != nil {
				return err
			}
			fmt.Fprintln(out, said)
		case <-time.After(200 * time.Millisecond):
		}
	}
	fmt.Fprintln(out, "Pairing is closed.")
	return nil
}
