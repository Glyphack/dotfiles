/**
 * What a title and the link that kobo-draw makes of it have in common: its link
 * has a space for each character that Obsidian does not allow in a name.
 */
export function drawingKey(title: string): string {
	return title
		.replace(/^\[\[(.*)\]\]$/, '$1')
		.replace(/[*"\\/<>:|?#^[\]\p{Cc}]/gu, ' ')
		.replace(/\s+/g, ' ')
		.trim()
		.toLowerCase();
}
