package main

import "testing"

func TestHTML(t *testing.T) {
	for markdown, want := range map[string]string{
		"": "",
		"A [link](https://e.com/?a=1&b=2) and ![[file.png]] and [[Note|a note]].": `<p dir="auto">A <a href="https://e.com/?a=1&amp;b=2">link</a> and  and a note.</p>`,
		"```js\na < b\n```": "<pre><code>a &lt; b\n</code></pre>",
		"- [x] done\n\nIt costs $5 and $6, but $a_1 + b_1$ is ==math==.": "<ul>\n<li dir=\"auto\"> done</li>\n</ul>\n<p dir=\"auto\">It costs $5 and $6, but a_1 + b_1 is <mark>math</mark>.</p>",
		"One[^1]\n\n[^1]: The note.":                                     "<p dir=\"auto\">One<sup id=\"fnref:1\"><a href=\"#fn:1\">1</a></sup></p>\n<div>\n<hr/>\n<ol>\n<li id=\"fn:1\" dir=\"auto\">\n<p>The note.\u00a0<a href=\"#fnref:1\"></a></p>\n</li>\n</ol>\n</div>",
		"`[[a]]` [[b]] https://e.com/==c==/":                             `<p dir="auto"><code>[[a]]</code> b <a href="https://e.com/==c==/">https://e.com/==c==/</a></p>`,
		"![a](app://x.png)![b](https://e.com/b.png)":                     `<p dir="auto"><img src="https://e.com/b.png" alt="b"/></p>`,
		"<script>alert(1)</script>\n\n<div onclick=\"x()\">a<br>b&nbsp;c</div>\n\n<a href=\"javascript:x\">link</a>": "<div>a<br/>b\u00a0c</div>\n<p dir=\"auto\">link</p>",
		"Broken </b> <i>HTML\n\nnext": "<p dir=\"auto\">Broken  <i>HTML</i></p><i>\n<p>next</p>\n</i>",
	} {
		if got := htmlOf(markdown); got != want {
			t.Errorf("%q\n got %q\nwant %q", markdown, got, want)
		}
	}
}
