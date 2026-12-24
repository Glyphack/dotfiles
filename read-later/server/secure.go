package main

// Who may ask: the certificate of this computer, the Kobos that are paired, and
// their secrets. All of it is in a folder that only you can read, not in the
// vault and not in git.

import (
	"crypto/ecdsa"
	"crypto/elliptic"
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
	"io/fs"
	"math/big"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func randomHex(bytes int) string {
	data := make([]byte, bytes)
	rand.Read(data)
	return hex.EncodeToString(data)
}

// The certificate

// identityIn is the certificate of this computer and its fingerprint, which the
// Kobo keeps: it talks to nobody else. Made once. A new one means pairing again.
func identityIn(folder string) (tls.Certificate, string, error) {
	keyFile, certFile := filepath.Join(folder, "key.pem"), filepath.Join(folder, "cert.pem")
	if _, err := os.Stat(certFile); errors.Is(err, fs.ErrNotExist) {
		if err := makeIdentity(keyFile, certFile); err != nil {
			return tls.Certificate{}, "", err
		}
	}
	cert, err := tls.LoadX509KeyPair(certFile, keyFile)
	if err != nil {
		return tls.Certificate{}, "", err
	}
	return cert, sha256Hex(cert.Certificate[0]), nil
}

func makeIdentity(keyFile, certFile string) error {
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
		Subject:      pkix.Name{CommonName: "read-later"},
		NotBefore:    time.Now().AddDate(0, 0, -1),
		NotAfter:     time.Now().AddDate(50, 0, 0),
	}
	cert, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		return err
	}
	// The certificate last: it says that both are there.
	if err := writeSecret(keyFile, pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyBytes})); err != nil {
		return err
	}
	return writeSecret(certFile, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: cert}))
}

func writeSecret(file string, data []byte) error {
	draft := file + ".tmp"
	if err := os.WriteFile(draft, data, 0o600); err != nil {
		return err
	}
	return os.Rename(draft, file)
}

// The paired Kobos

type kobo struct {
	Name string `json:"name"`
	// SHA-256 of its secret. The secret itself is only on the Kobo.
	Hash   string    `json:"hash"`
	Paired time.Time `json:"paired"`
}

// kobos is the file with the paired Kobos. It is read each time, so `forget` in
// another window works at once.
type kobos string

func (file kobos) list() ([]kobo, error) {
	data, err := os.ReadFile(string(file))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	} else if err != nil {
		return nil, err
	}
	var list []kobo
	return list, json.Unmarshal(data, &list)
}

func (file kobos) save(list []kobo) error {
	data, err := json.MarshalIndent(list, "", "\t")
	if err != nil {
		return err
	}
	return writeSecret(string(file), data)
}

// add returns the secret of a new Kobo. It is given to it once, and not kept here.
func (file kobos) add(name string) (string, error) {
	list, err := file.list()
	if err != nil {
		return "", err
	}
	secret := randomHex(32)
	return secret, file.save(append(list, kobo{Name: name, Hash: sha256Hex([]byte(secret)), Paired: time.Now()}))
}

// forget is false when no Kobo has that name.
func (file kobos) forget(name string) (bool, error) {
	list, err := file.list()
	if err != nil {
		return false, err
	}
	left := slices.DeleteFunc(slices.Clone(list), func(k kobo) bool { return k.Name == name })
	if len(left) == len(list) {
		return false, nil
	}
	return true, file.save(left)
}

// knows says whether this is the Authorization header of a paired Kobo.
func (file kobos) knows(authorization string) (bool, error) {
	list, err := file.list()
	if err != nil {
		return false, err
	}
	hash := sha256Hex([]byte(strings.TrimPrefix(authorization, "Bearer ")))
	known := 0
	for _, k := range list {
		known |= subtle.ConstantTimeCompare([]byte(hash), []byte(k.Hash))
	}
	return known == 1, nil
}

var notInDeviceName = regexp.MustCompile(`[^\p{L}\p{N} ._'-]`)

// cleanName is a name from outside, for the terminal and the list: one line of
// plain characters.
func cleanName(name string) string {
	runes := []rune(strings.TrimSpace(notInDeviceName.ReplaceAllString(name, "")))
	if len(runes) == 0 {
		return "Kobo"
	}
	return string(runes[:min(len(runes), 64)])
}
