package main

// The files of the vault, for a program next to Obsidian and iCloud. It only
// reaches Reading and Clippings, and os.Root follows no link out of them. A file
// is written whole under another name and then put in place, after a last look
// that nobody changed it meanwhile.

import (
	"cmp"
	"crypto/rand"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
)

// notDownloaded: iCloud has not brought a file to this computer, so it is not
// known what is in the vault.
type notDownloaded string

func (where notDownloaded) Error() string {
	return "iCloud has not downloaded everything in " + string(where) + ". Open that folder in Finder and wait, then try again."
}

// Of a file that is being written. Obsidian and iCloud leave names with a dot in
// front alone.
const draftStart, draftEnd = ".read-later-", ".tmp"

var linkName = regexp.MustCompile(`^\[\[(?:.*\|)?(.*)\]\]$`)

type note struct {
	// From the vault, like Reading/Inbox/Title.md.
	path       string
	name       string
	properties map[string]yaml.Node
	created    time.Time
}

// property is a property as plain text, with a list in one line and links as their name.
func (n note) property(name string) string {
	node := n.properties[name]
	items := node.Content
	if node.Kind == yaml.ScalarNode {
		items = []*yaml.Node{&node}
	}
	var texts []string
	for _, item := range items {
		if text := linkName.ReplaceAllString(item.Value, "$1"); text != "" && item.Tag != "!!null" {
			texts = append(texts, text)
		}
	}
	return strings.Join(texts, ", ")
}

// address is a property with a web address, without tracking.
func (n note) address(name string) string {
	if value := n.properties[name].Value; hostOf(value) != "" {
		return cleanURL(value)
	}
	return ""
}

type files struct {
	// By their name in the vault: Reading and Clippings.
	roots map[string]*os.Root
	// The notes as they were read last, by path.
	known map[string]knownNote
}

type knownNote struct {
	note
	size    int64
	changed time.Time
}

func openFiles(vault string) (*files, error) {
	root, err := os.OpenRoot(vault)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	f := &files{roots: map[string]*os.Root{}, known: map[string]knownNote{}}
	for _, name := range []string{"Reading", "Clippings"} {
		if err := root.MkdirAll(name, 0o755); err != nil {
			return nil, err
		}
		folder, err := root.OpenRoot(name)
		if err != nil {
			return nil, err
		}
		f.roots[name] = folder
		// Left by a server that was killed while it wrote.
		err = fs.WalkDir(folder.FS(), ".", func(file string, entry fs.DirEntry, err error) error {
			if err == nil && strings.HasPrefix(entry.Name(), draftStart) && strings.HasSuffix(entry.Name(), draftEnd) {
				err = folder.Remove(file)
			}
			return err
		})
		if err != nil {
			return nil, err
		}
	}
	return f, nil
}

func (f *files) at(file string) (*os.Root, string) {
	name, rest, _ := strings.Cut(file, "/")
	return f.roots[name], cmp.Or(rest, ".")
}

// exists is also true for a file that iCloud keeps elsewhere.
func (f *files) exists(file string) bool {
	root, name := f.at(file)
	_, err := root.Lstat(name)
	_, elsewhere := root.Lstat(path.Join(path.Dir(name), "."+path.Base(name)+".icloud"))
	return err == nil || elsewhere == nil
}

// read is empty when there is no such file.
func (f *files) read(file string) (string, error) {
	root, name := f.at(file)
	text, err := root.ReadFile(name)
	if !errors.Is(err, fs.ErrNotExist) {
		return string(text), err
	}
	if f.exists(file) {
		return "", notDownloaded(file)
	}
	return "", nil
}

// notes are the notes in a folder and the folders in it, the oldest first.
func (f *files) notes(folder string) ([]note, error) {
	root, start := f.at(folder)
	top, _, _ := strings.Cut(folder, "/")
	var notes []note
	err := fs.WalkDir(root.FS(), start, func(name string, entry fs.DirEntry, err error) error {
		hidden := name != "." && strings.HasPrefix(path.Base(name), ".")
		switch {
		case errors.Is(err, fs.ErrNotExist):
			return nil
		case err != nil:
			return err
		case hidden && strings.HasSuffix(name, ".icloud"):
			return notDownloaded(folder)
		case hidden && entry.IsDir():
			return fs.SkipDir
		case hidden || !entry.Type().IsRegular() || path.Ext(name) != ".md":
			return nil
		}
		note, err := f.note(path.Join(top, name), entry)
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		notes = append(notes, note)
		return err
	})
	slices.SortFunc(notes, func(a, b note) int {
		return cmp.Or(a.created.Compare(b.created), strings.Compare(a.path, b.path))
	})
	return notes, err
}

func (f *files) note(file string, entry fs.DirEntry) (note, error) {
	info, err := entry.Info()
	if err != nil {
		return note{}, err
	}
	if known := f.known[file]; known.size == info.Size() && known.changed.Equal(info.ModTime()) {
		return known.note, nil
	}
	text, err := f.read(file)
	if err != nil {
		return note{}, err
	}
	n := note{path: file, name: strings.TrimSuffix(path.Base(file), ".md"), created: createdAt(info)}
	if parts := frontMatter.FindStringSubmatch(text); parts != nil {
		// Broken properties are as good as none, as in Obsidian.
		if yaml.Unmarshal([]byte(parts[1]), &n.properties) != nil {
			n.properties = nil
		}
	}
	f.known[file] = knownNote{note: n, size: info.Size(), changed: info.ModTime()}
	return n, nil
}

// edit changes a text file, and makes it when it is missing. It is written only
// when its text changes.
func (f *files) edit(file string, change func(text string) string) error {
	root, name := f.at(file)
	for range 5 {
		before, err := f.read(file)
		if err != nil {
			return err
		}
		after := change(before)
		if after == before {
			return nil
		}
		if err := root.MkdirAll(path.Dir(name), 0o755); err != nil {
			return err
		}
		draft := path.Join(path.Dir(name), draftStart+rand.Text()+draftEnd)
		if err := writeDraft(root, draft, after); err != nil {
			return errors.Join(err, root.Remove(draft))
		}
		// Somebody may have typed in it since it was read: then start again with
		// that text.
		if now, err := f.read(file); err != nil || now != before {
			root.Remove(draft)
			continue
		}
		return root.Rename(draft, name)
	}
	return fmt.Errorf("%s keeps changing", file)
}

func writeDraft(root *os.Root, name, text string) error {
	file, err := root.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return err
	}
	_, err = file.WriteString(text)
	return errors.Join(err, file.Sync(), file.Close())
}

// move puts a note in another folder of Reading, under a name that is free there.
func (f *files) move(n note, folder string) error {
	root, from := f.at(n.path)
	_, to := f.at(f.freePath(folder, n.name))
	if err := root.MkdirAll(path.Dir(to), 0o755); err != nil {
		return err
	}
	return root.Rename(from, to)
}

// freePath is Title.md, Title 1.md and so on.
func (f *files) freePath(folder, name string) string {
	file := path.Join(folder, name+".md")
	for i := 1; f.exists(file); i++ {
		file = path.Join(folder, fmt.Sprintf("%s %d.md", name, i))
	}
	return file
}
