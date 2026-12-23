// Made up articles in the Markdown that Web Clipper writes, with what can go wrong between two renderers.
export const SAMPLES = {
	plain: `# A walk along the canal

It was *late* when we set out, and **nobody** had thought of a lamp. "We will manage," she said, and she was right, mostly.

The second paragraph has a [link to the web](https://example.com/canal?a=1&b=2), some \`inline code\`, a ~~mistake~~ and a line
that breaks here without an empty line.

## Lists

- one item
- another with **bold**
  - a nested one
  - and its sister
- the last

1. first
2. second
3. third

> A quote from somebody who walked there before.
> It has two lines.

---

The end, with an ellipsis... and a dash -- and 'single' quotes.
`,
	code: `Some text before.

\`\`\`js
const a = 1 < 2 && "x";
// a comment
\`\`\`

    indented code

And \`<b>not bold</b>\` after it. A bare address https://example.com/page and one in brackets <https://example.com/other>.
A word like example.com is no link.
`,
	table: `| Year | Boats | Note |
| --- | ---: | --- |
| 1901 | 12 | the *first* count |
| 1902 | 15 | after the flood |

Text after the table.

- [ ] a task that is open
- [x] a task that is done
`,
	pictures: `![A boat](https://example.com/boat.png)

Text with a picture ![small](https://example.com/s.png "The title") inside. A picture of the vault: ![[boat.png]] is not there.

<figure><img src="https://example.com/f.png" alt="In a figure"><figcaption>The caption of the figure.</figcaption></figure>

A <span style="color:red">colored</span> word, a hard&nbsp;space, an &amp; and a <br> break.
`,
	notes: `The claim has a source.[^1] And a second one.[^long]

A ==marked passage== in the text, a [[Note|link to a note]] and [[Another note]], a #tag and a comment %%hidden%% that is not shown.

> [!info] About this
> The text of the callout.

[^1]: The first source.
[^long]: The second source, with *emphasis*.
`,
	other: `این اول است.

در مصاحبه‌ای می‌گوید که نه. بعد رفت.

Soft­hyphen, “curly quotes”, an em dash \u2014 and math $a^2 + b^2$ in a line.

$$
x = \\frac{1}{2}
$$

Term
: not a definition list in Obsidian

Line one  
line two with two spaces before the break.

* star list
+ plus list

### A heading with \`code\` and a [link](https://example.com)
`,
};
