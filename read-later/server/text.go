package main

import (
	"regexp"
	"strings"
	"unicode"
)

// space is the white space of JavaScript, in which Dots is written. Go's own \s
// leaves out the hard space.
const space = `[\s\v\x{a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}]`

var (
	spaces = regexp.MustCompile(space + `+`)
	// Soft hyphens and zero width spaces: in the page, never in what you read.
	invisible = strings.NewReplacer("\u00ad", "", "\u200b", "", "\u2060", "", "\ufeff", "")
	// The half space of Persian and what holds an emoji together. They are part
	// of how a word is written, but not every device keeps them.
	joiners = strings.NewReplacer("\u200c", "", "\u200d", "")
)

func isSpace(r rune) bool {
	return unicode.IsSpace(r) && r != '\u0085' || r == '\ufeff'
}

func trim(text string) string {
	return strings.TrimFunc(text, isSpace)
}

func trimRight(text string) string {
	return strings.TrimRightFunc(text, isSpace)
}

func collapse(text string) string {
	return trim(spaces.ReplaceAllString(invisible.Replace(text), " "))
}

// comparable is only to compare: two texts that look the same are the same.
func comparable(text string) string {
	return joiners.Replace(collapse(text))
}

func same(a, b string) bool {
	return comparable(a) == comparable(b)
}

// letters is to compare sentences: quotes, dashes and spaces are not the same everywhere.
func letters(text string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			return r
		}
		return -1
	}, strings.ToLower(comparable(text)))
}
