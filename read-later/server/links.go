package main

// Web addresses, file names and Links.md, by the rules of Dots
// (obsidian/src/reading/links.ts and page.ts).

import (
	"regexp"
	"strings"
	"unicode/utf8"
)

var (
	webAddress = regexp.MustCompile(`(?i)^https?://(?:[^\s/?#@]*@)?([^\s/?#@:<>\[\]\\^|%]+(?::\d+)?)(?:[/?#]|$)`)
	fragment   = regexp.MustCompile(`#?:~:text=.*$`)
	tracking   = regexp.MustCompile(`(?i)^(?:utm_.*|_?hsenc|_?hsmi|hsctatracking|__hs[a-z]*|mc_[ce]id|fbclid|gclid|gclsrc|dclid|gbraid|wbraid|msclkid|yclid|twclid|ttclid|li_fat_id|igshid|igsh|_gl|_ga|mkt_tok|oly_(?:anon|enc)_id|vero_(?:id|conv)|wickedid|srsltid|_openstat|cmpid|ref_src|ref_url|s_kwcid|__readwiseLocation)$`)
	// The `si` of a shared video. On other sites it can mean something.
	youTubeTracking = regexp.MustCompile(`(?i)^(?:si|pp|feature)$`)
	youTube         = regexp.MustCompile(`^(?:(?:www|m|music)\.)?(?:youtube\.com|youtu\.be)$`)
	urlInText       = regexp.MustCompile(`(?i)https?://[^\s<>"]+`)
	notInName       = regexp.MustCompile(`[#|^\[\]<>:"/\\?*\p{Cc}]`)
)

// hostOf is empty for what is not a web address. Anything else in a link or a
// page is not to be trusted.
func hostOf(address string) string {
	if parts := webAddress.FindStringSubmatch(trim(address)); parts != nil {
		return strings.ToLower(parts[1])
	}
	return ""
}

func isYouTube(address string) bool {
	return youTube.MatchString(hostOf(address))
}

// cleanURL is the address without tracking. This is the ID of an article.
func cleanURL(address string) string {
	url := fragment.ReplaceAllString(trim(address), "")
	page, hash := url, ""
	if at := strings.Index(url, "#"); at != -1 {
		page, hash = url[:at], url[at:]
	}
	page, query, _ := strings.Cut(page, "?")
	params := strings.Split(query, "&")
	var kept []string
	for _, param := range params {
		name, _, _ := strings.Cut(param, "=")
		if !tracking.MatchString(name) && !(isYouTube(url) && youTubeTracking.MatchString(name)) {
			kept = append(kept, param)
		}
	}
	// Left as it was when there is no tracking.
	if len(kept) == len(params) {
		return url
	}
	if len(kept) > 0 {
		page += "?" + strings.Join(kept, "&")
	}
	return page + hash
}

// urlsIn are the web addresses in a text, like the title and link that an app shares.
func urlsIn(text string) []string {
	var urls []string
	for _, url := range urlInText.FindAllString(text, -1) {
		if url = withoutPunctuation(url); hostOf(url) != "" {
			urls = append(urls, url)
		}
	}
	return urls
}

// withoutPunctuation: the dot or bracket after a link in a sentence is not part of it.
func withoutPunctuation(url string) string {
	const marks = `.,;:!?'*]`
	url = strings.TrimRight(url, marks)
	for strings.HasSuffix(url, ")") && strings.Count(url, ")") > strings.Count(url, "(") {
		url = strings.TrimRight(url[:len(url)-1], marks)
	}
	return url
}

func addLink(list, url string) string {
	url = cleanURL(url)
	for _, known := range urlsIn(list) {
		if cleanURL(known) == url {
			return list
		}
	}
	if list != "" && !strings.HasSuffix(list, "\n") {
		list += "\n"
	}
	return list + "- [ ] " + url + "\n"
}

// maxName: a file name is at most 255 bytes, and "-highlights.md" can come behind it.
const maxName = 200

// fileNameOf is the file name Web Clipper would give the note.
func fileNameOf(title string) string {
	name := trim(strings.TrimLeft(notInName.ReplaceAllString(title, ""), "."))
	if len(name) > maxName {
		end := maxName
		for !utf8.RuneStart(name[end]) {
			end--
		}
		name = trim(name[:end])
	}
	if name == "" {
		return "Untitled"
	}
	return name
}
