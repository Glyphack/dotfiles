// Made up articles for the bench.
export const note = (properties, body) =>
	`---\n${Object.entries(properties).map(([key, value]) => `${key}: ${value}`).join('\n')}\n---\n${body}\n`;

const filler = (i) =>
	`Paragraph ${i} goes on about margins and readers. It has **bold text** and [a link](https://example.com/${i}) in it. Nobody will set paragraph ${i} apart from the others, unless they look at its number.`;

/** Long, with the word "set" ten times and more, and "sunset" in between. */
export const LONG = note(
	{
		created: '2026-12-20',
		title: '"The long read"',
		source: '"https://example.com/long"',
		author: '\n  - "[[Ann Lee]]"',
		site: '"Example"',
		image: '"https://picsum.photos/id/24/600/400"',
	},
	[
		'It was sunset when the reset began.',
		...Array.from({ length: 150 }, (_, i) => (i % 25 === 24 ? `## Part ${i}\n\n${filler(i)}` : filler(i))),
		'- a list with one item\n- and **another** item',
		'The end.',
	].join('\n\n'),
);

export const SHORT = (source, title = 'Short') =>
	note({ title: `"${title}"`, source: `"${source}"` }, `This is ${title}. It is a short text.`);

/** One paragraph for each house: the same word everywhere, and a sentence that is only there. */
export const WORD = 'lantern';
export const SENTENCE = (house) => `After that came evening ${house} with rain.`;
export const houses = (source, title, many = 40) =>
	note(
		{ title: `"${title}"`, source: `"${source}"`, author: '\n  - "[[Ann Lee]]"' },
		Array.from({ length: many }, (_, i) =>
			`Paragraph ${i + 1} begins here. The keeper of house ${i + 1} lit the ${i % 3 ? WORD : `**${WORD}**`} before dark. ${SENTENCE(i + 1)}\n\n${'Nothing much happened, and it took a while. '.repeat(8).trim()}`,
		).join('\n\n'),
	);
