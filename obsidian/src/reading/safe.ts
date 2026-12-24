/**
 * Text of a web page, before it goes into a note and when it is shown. It is
 * only text: nothing in it runs, and its links go to the web. Doing it twice
 * changes nothing more.
 */

const FENCE = /^((?:[ \t]*(?:>|[-*+]|\d+[.)]))*[ \t]*(?:`{3,}|~{3,}))([^`\n]+)$/gm;
/** Code blocks that are only colored. Dataview for one runs the blocks in its own language. */
const COLORED =
	/^\s*(?:js|javascript|jsx|ts|typescript|tsx|json|ya?ml|toml|html|xml|css|scss|sql|sh|bash|shell|zsh|fish|console|py|python|rb|ruby|go|rs|rust|java|kotlin|swift|c|cpp|c\+\+|cs|csharp|php|lua|r|diff|haskell|elixir|zig|nix|text|plaintext)\s*$/i;

/** Without what other plugins run: blocks in their language, `$= code` of Dataview and <% code %> of Templater. */
function withoutCommands(text: string): string {
	// The zero width space cannot be seen.
	return text
		.replace(FENCE, (line: string, fence: string, language: string) =>
			COLORED.test(language) ? line : fence,
		)
		.replace(/`(?=\$=)|<(?=%)/g, '$&\u200b');
}

/** The text of a web page. */
export function pageText(text: string): string {
	return webLinksOnly(withoutCommands(text));
}

/** No link that opens a file or another app: Obsidian writes a note for some obsidian:// links. */
function webLinksOnly(text: string): string {
	const other = String.raw`(?=\s*<?(?!https?:|mailto:|data:image/)[a-z][a-z0-9+.-]*:)`;
	return text
		.replace(new RegExp(String.raw`\]\(${other}`, 'gi'), ']\\(')
		.replace(new RegExp(String.raw`^([ \t]*)\[([^\]\n]+)\]:${other}`, 'gim'), '$1\\[$2]:');
}

/**
 * Only links to the web and to notes. The app hands any other address to the
 * computer, and an obsidian:// one in a web page can write over your notes.
 */
export function keepWebLinks(root: HTMLElement): void {
	root.querySelectorAll('a[href]:not(.internal-link, .tag)').forEach((el) => {
		if (!/^(?:https?:|mailto:|#)/i.test(el.getAttribute('href') ?? '')) {
			el.replaceWith(...Array.from(el.childNodes));
		}
	});
}
