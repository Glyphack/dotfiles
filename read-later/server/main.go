// Read later: the server on the computer that has the vault. A paired Kobo asks
// it for the Inbox and tells it what you did, and it reads and writes the notes
// at once.
package main

import (
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"time"
)

const usage = `read-later [vault]         serve the vault to your Kobo
read-later pair [vault]    the same, and pair a Kobo first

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
	vault := os.Getenv("vault")
	if len(args) > 0 {
		vault = args[0]
	}
	if _, err := os.Stat(filepath.Join(vault, ".obsidian")); vault == "" || err != nil {
		return fmt.Errorf("%q is not an Obsidian vault\n\n%s", vault, usage)
	}
	files, err := openFiles(vault)
	if err != nil {
		return err
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	folder := filepath.Join(home, ".config", "read-later")
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return err
	}
	cert, fingerprint, err := identityIn(folder)
	if err != nil {
		return err
	}
	kobos := kobos(filepath.Join(folder, "kobos.json"))
	s := &server{reading: reading{files}, kobos: kobos, pairing: &pairing{fingerprint: fingerprint, kobos: kobos}}
	listener, err := net.Listen("tcp", fmt.Sprintf(":%d", port))
	if err != nil {
		return fmt.Errorf("%w\nIf read-later runs already, stop that one first", err)
	}
	fmt.Printf("Read later serves %s. Stop it with Ctrl+C.\n", vault)
	fmt.Println("The Kobo finds this computer by itself. If it does not, type the address there:")
	all, _ := net.InterfaceAddrs()
	for _, address := range all {
		if ip, ok := address.(*net.IPNet); ok && ip.IP.IsPrivate() && ip.IP.To4() != nil {
			fmt.Printf("  %s:%d\n", ip.IP, port)
		}
	}
	if pair {
		s.pairing.openUntil = time.Now().Add(openFor)
		go s.pairing.dialog(os.Stdin)
	}
	go s.answerFinders()
	return s.serve(listener, cert)
}
