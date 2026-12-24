// Read later: the server on the computer that has the vault. A paired Kobo asks
// it for the Inbox and tells it what you did, and it reads and writes the notes
// at once.
//
//	GET  /inbox         {"waiting":[],"articles":[...]}: the Inbox as it is now.
//	                    304 without it when the ETag the Kobo sends is still right
//	POST /messages      a list of changes, applied before it answers
//	POST /pair          a Kobo asks to pair; only in the three minutes after `pair`
//	POST /pair/result   its proof, and then whether you typed its code
//
// Always TLS, with a certificate of its own that the Kobo keeps at pairing.
// Everything but pairing needs the secret of a paired Kobo.
package main

import (
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"strings"
)

const usage = `read-later [vault]         serve the vault to your Kobo
read-later pair [vault]    the same, and pair a Kobo first
read-later kobos           the paired Kobos
read-later forget <name>   one that may not sync any more

Without [vault] it is the folder in the variable vault.`

func main() {
	log.SetFlags(log.Ltime)
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(args []string) error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	folder := filepath.Join(home, ".config", "read-later")
	if err := os.MkdirAll(folder, 0o700); err != nil {
		return err
	}
	// Also when it was there already.
	if err := os.Chmod(folder, 0o700); err != nil {
		return err
	}
	kobos := kobos(filepath.Join(folder, "devices.json"))
	command := ""
	if len(args) > 0 {
		command = args[0]
	}
	switch command {
	case "-h", "--help", "help":
		fmt.Println(usage)
		return nil
	case "kobos":
		list, err := kobos.list()
		for _, k := range list {
			fmt.Printf("%s, paired on %s\n", k.Name, k.Paired.Format("2 January 2006"))
		}
		return err
	case "forget":
		name := strings.Join(args[1:], " ")
		gone, err := kobos.forget(name)
		if err == nil && !gone {
			err = fmt.Errorf("no Kobo has the name %q, see: read-later kobos", name)
		}
		return err
	case "pair":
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
	cert, fingerprint, err := identityIn(folder)
	if err != nil {
		return err
	}
	s := &server{reading: reading{files}, kobos: kobos, pairing: &pairing{fingerprint: fingerprint, kobos: kobos}}
	listener, err := net.Listen("tcp", fmt.Sprintf(":%d", port))
	if err != nil {
		return fmt.Errorf("%w\nIf read-later runs already, stop that one first", err)
	}
	go s.answerFinders()
	ended := make(chan error)
	go func() { ended <- s.serve(listener, cert) }()
	fmt.Printf("Read later serves %s. Stop it with Ctrl+C.\n", vault)
	fmt.Printf("The Kobo finds this computer by itself. If it does not, type this address there: %s\n", strings.Join(addresses(), " or "))
	if command == "pair" {
		if err := s.pairing.dialog(os.Stdin, os.Stdout); err != nil {
			return err
		}
	}
	return <-ended
}

// addresses are those of this computer on the network at home.
func addresses() []string {
	var list []string
	all, _ := net.InterfaceAddrs()
	for _, address := range all {
		if ip, ok := address.(*net.IPNet); ok && ip.IP.IsPrivate() && ip.IP.To4() != nil {
			list = append(list, fmt.Sprintf("%s:%d", ip.IP, port))
		}
	}
	return list
}
