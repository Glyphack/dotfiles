// Cobble: the server on the computer that has the vault. A paired Kobo asks
// it for the Inbox and tells it what you did, and it reads and writes the notes
// at once.
package main

import (
	"crypto/tls"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

const usage = `cobble [vault]         serve the vault to your Kobo
cobble pair [vault]    the same, and pair a Kobo first

Without [vault] it is the folder in the variable vault.`

func main() {
	log.SetFlags(log.Ltime)
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(args []string) error {
	pair := len(args) > 0 && args[0] == "pair"
	if pair {
		args = args[1:]
	}
	vaultFolder := os.Getenv("vault")
	if len(args) > 0 {
		vaultFolder = args[0]
	}
	if _, err := os.Stat(filepath.Join(vaultFolder, ".obsidian")); vaultFolder == "" || err != nil {
		return fmt.Errorf("%q is not an Obsidian vault\n\n%s", vaultFolder, usage)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	folder := filepath.Join(home, ".config", "cobble")
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return err
	}
	listener, err := net.Listen("tcp", fmt.Sprintf(":%d", port))
	if err != nil {
		return fmt.Errorf("%w\nIf Cobble runs already, stop that one first: pkill cobble", err)
	}
	cert, fingerprint, err := identityIn(folder)
	if err != nil {
		return err
	}
	vault, err := openVault(vaultFolder)
	if err != nil {
		return err
	}
	s := &server{vault: vault, kobos: kobos(filepath.Join(folder, "kobos.json")), fingerprint: fingerprint}
	fmt.Printf("Cobble serves %s.\n", vaultFolder)
	fmt.Println("The Kobo finds this computer by itself. If it does not, type the address there:")
	all, _ := net.InterfaceAddrs()
	for _, address := range all {
		if ip, ok := address.(*net.IPNet); ok && ip.IP.IsPrivate() && ip.IP.To4() != nil {
			fmt.Printf("  %s:%d\n", ip.IP, port)
		}
	}
	if pair {
		s.openUntil = time.Now().Add(openFor)
		go s.pairDialog()
	}
	go s.answerFinders()
	web := http.Server{
		Handler:      s.handler(),
		TLSConfig:    &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
		ReadTimeout:  30 * time.Second,
		WriteTimeout: 60 * time.Second,
	}
	return web.ServeTLS(listener, "", "")
}
