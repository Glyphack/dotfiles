package main

// Who may ask: the certificate of this computer and the secrets of the paired
// Kobos. Both are in a folder that only you can read, not in the vault and not in
// git.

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
		Subject:      pkix.Name{CommonName: "read-later"},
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
	return hashes, json.Unmarshal(data, &hashes)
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
func (file kobos) knows(authorization string) (bool, error) {
	hashes, err := file.hashes()
	hash := sha256Hex([]byte(strings.TrimPrefix(authorization, "Bearer ")))
	known := 0
	for _, each := range hashes {
		known |= subtle.ConstantTimeCompare([]byte(hash), []byte(each))
	}
	return known == 1, err
}
