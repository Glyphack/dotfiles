/**
 * Keeps the Inbox and the Kobo the same, through the server. It can stop
 * anywhere and start again: a message is only deleted when what it says is in
 * the vault and on the server, and applying it a second time changes nothing.
 */
import { App, Notice, Plugin, debounce, requestUrl } from 'obsidian';
import { editFile } from '../vault';
import { withTimeout } from './fetch';
import type { InboxArticle, Reading } from './index';
import { parseUrl } from './links';
import {
	Account,
	Message,
	ReadingServer,
	Refused,
	Row,
	joinMessages,
	notesIn,
} from './server';

const SOON_MS = 10000;
/** An article goes as a whole, so not every time you stop scrolling. */
const AFTER_READING_MS = 60000;
/** Between two times that Obsidian comes to the front. */
const PAUSE_MS = 60000;
/** How late the files of another device can be. */
const LATE_MS = 60 * 60000;
const LOCAL = 'dots-reading-sync';

/** What only this device knows. */
interface Local {
	/** The articles on the server, with since when they are not in this Inbox. 0 when they were. */
	missing: Record<string, number>;
	/** The articles the server refused, with the version it refused. */
	refused: Record<string, string>;
	/** The failure that was shown last, until it works again. */
	failure: string;
}

export class ReadingSync {
	private readonly app: App;
	private running: Promise<void> | null = null;
	private isAskedAgain = false;
	private startedAt = 0;
	private readonly problemsPath: string;
	/** After a change in the Inbox. */
	readonly soon = debounce(() => void this.auto(), SOON_MS, true);
	private readonly afterReading = debounce(() => void this.auto(), AFTER_READING_MS, true);

	constructor(
		private readonly reading: Reading,
		private readonly account: () => Account | null,
		folder: string,
	) {
		this.app = reading.app;
		this.problemsPath = `${folder}/Sync problems.md`;
	}

	start(plugin: Plugin): void {
		plugin.addCommand({
			id: 'sync-reading',
			name: 'Sync reading',
			icon: 'refresh-cw',
			checkCallback: (checking) => {
				const account = this.account();
				if (account && !checking) {
					this.reading.try(
						'sync reading',
						this.sync(account).then(() => void new Notice('Reading is synced.')),
					);
				}
				return account !== null;
			},
		});
		const onFront = () => {
			if (Date.now() - this.startedAt > PAUSE_MS) {
				void this.auto();
			}
		};
		plugin.registerDomEvent(window, 'focus', onFront);
		plugin.registerDomEvent(document, 'visibilitychange', () => {
			if (!document.hidden) {
				onFront();
				return;
			}
			// The phone stops the app soon after this.
			this.soon.run();
			this.afterReading.run();
		});
		plugin.register(() => {
			this.soon.cancel();
			this.afterReading.cancel();
		});
		void this.auto();
	}

	positionChanged(): void {
		if (document.hidden) {
			void this.auto();
		} else {
			this.afterReading();
		}
	}

	/** Without you asking: silent when it works, and the same failure is shown once. */
	private async auto(): Promise<void> {
		const account = this.account();
		if (!account || !navigator.onLine) {
			return;
		}
		try {
			await this.sync(account);
		} catch (error) {
			const failure = error instanceof Error ? error.message : String(error);
			if (this.local().failure !== failure) {
				this.setLocal({ failure });
				new Notice(`Reading does not sync: ${failure}`);
			}
		}
	}

	/** One at a time. Asked for while it runs, it runs again a little later. */
	private sync(account: Account): Promise<void> {
		if (this.running) {
			this.isAskedAgain = true;
			return this.running;
		}
		this.startedAt = Date.now();
		this.running = this.run(account).finally(() => {
			this.running = null;
			if (this.isAskedAgain) {
				this.isAskedAgain = false;
				this.soon();
			}
		});
		return this.running;
	}

	private async run(account: Account): Promise<void> {
		const server = new ReadingServer(account, (request) => withTimeout(requestUrl(request)));
		await this.reading.whenIndexed();
		for (let last = 0; ; ) {
			const messages = await server.messages();
			await this.applyAll(messages);
			// Before the messages go: the Kobo takes the server's copy of an
			// article as the newest as soon as no message about it waits.
			await this.upload(server);
			const id = messages[messages.length - 1]?.id;
			if (id === undefined) {
				break;
			}
			if (id <= last) {
				throw new Error('The server does not delete its messages.');
			}
			last = id;
			await server.deleteMessages(messages.map((message) => message.id));
		}
		this.setLocal({ failure: '' });
	}

	// From the server

	private async applyAll(messages: Message[]): Promise<void> {
		let problems = 0;
		for (const joined of joinMessages(messages)) {
			try {
				await this.apply(joined);
			} catch (error) {
				console.error('Reading: apply a message', error);
				await this.putAside(joined, error);
				problems++;
			}
		}
		if (problems > 0) {
			new Notice(`${problems} changes from the Kobo are in ${this.problemsPath}.`, 0);
		}
	}

	private async apply(joined: Message[]): Promise<void> {
		const { reading } = this;
		const { kind, article, body, at } = joined[joined.length - 1]!;
		const known = notesIn(joined);
		const url = () => (parseUrl(article) ? article : missing('article'));
		const text = (name: string) => {
			const value = body[name] ?? '';
			return typeof value === 'string' ? value : missing(name);
		};
		const needed = (name: string) => text(name).trim() || missing(name);
		const passage = () => ({ text: needed('text'), context: text('context') });
		switch (kind) {
			case 'highlight':
				return reading.highlight(url(), { ...passage(), note: text('note') }, known);
			case 'unhighlight':
				return reading.unhighlight(url(), passage(), known);
			case 'article_note':
				return reading.setNote(url(), text('text'), known);
			case 'progress': {
				const { value } = body;
				return typeof value === 'number' && value >= 0 && value <= 1
					? reading.setProgress(url(), value, at)
					: missing('value');
			}
			case 'move': {
				const folder = { later: 'Later', archive: 'Archive' } as const;
				const to = needed('to');
				return reading.move(url(), folder[to as keyof typeof folder] ?? missing('to'));
			}
			case 'save_link':
				return reading.addLink(needed('url'));
			case 'book_highlight':
				return reading.highlightBook(
					{ file: needed('file'), title: text('title'), author: text('author') },
					{ ...passage(), note: text('note') },
					known,
				);
			default:
				throw new Error('This kind of change is not known.');
		}
	}

	/** What cannot be applied is kept as it came, so it is not lost and holds up nothing. */
	private async putAside(messages: Message[], error: unknown): Promise<void> {
		const why = error instanceof Error ? error.message : String(error);
		const block = `\`\`\`json\n${JSON.stringify(messages, null, 2)}\n\`\`\`\n`;
		await editFile(this.app, this.problemsPath, (text) =>
			text.includes(block) ? text : `${text}${text ? '\n' : ''}${why}\n\n${block}`,
		);
	}

	// To the server

	private async upload(server: ReadingServer): Promise<void> {
		const rows = new Map((await server.articles()).map((row) => [row.url, row]));
		const before = this.local();
		const missing: Local['missing'] = {};
		const refused: Local['refused'] = {};
		for (const article of await this.reading.inbox()) {
			const row = rows.get(article.url);
			rows.delete(article.url);
			missing[article.url] = 0;
			const next = await this.rowOf(article, row);
			if (before.refused[article.url] === next.updated_at) {
				refused[article.url] = next.updated_at;
				continue;
			}
			if (row && isSame(row, next)) {
				continue;
			}
			const html = await this.reading.html(article.file);
			if (!html) {
				continue;
			}
			try {
				await server.putArticle({ ...next, html });
			} catch (error) {
				if (!(error instanceof Refused)) {
					throw error;
				}
				refused[article.url] = next.updated_at;
				this.setLocal({ refused: { ...before.refused, ...refused } });
				new Notice(`"${article.title}" does not go to the Kobo. ${error.message}`, 0);
				// The copy from before would look like the newest to the Kobo.
				if (row) {
					await server.deleteArticle(article.url);
				}
			}
		}
		// An article that this device never had in its Inbox may be from another
		// one, and its file still on the way.
		for (const url of rows.keys()) {
			const since = before.missing[url] ?? Date.now();
			if (Date.now() - since >= LATE_MS) {
				await server.deleteArticle(url);
			} else {
				missing[url] = since;
			}
		}
		this.setLocal({ missing, refused });
	}

	private async rowOf(article: InboxArticle, row: Row | undefined): Promise<Row> {
		const { url, title, author, site, note, highlights, file } = article;
		let { position } = article;
		// Another device can have sent a newer position than the one in this vault.
		if (row && Date.parse(row.progress_at) > (position ? Date.parse(position.at) : 0)) {
			position = { progress: row.progress, at: row.progress_at };
			await this.reading.setProgress(url, position.progress, position.at);
		}
		return {
			url,
			title,
			author,
			site,
			note,
			highlights,
			progress: position?.progress ?? 0,
			progress_at: position?.at ?? '',
			// Tells whether the text on the server is the text of this note. In
			// seconds, because not every disk and sync keeps more.
			updated_at: new Date(Math.floor(file.stat.mtime / 1000) * 1000).toISOString(),
		};
	}

	// On this device

	private local(): Local {
		const local = this.app.loadLocalStorage(LOCAL) as Partial<Local> | null;
		return { missing: {}, refused: {}, failure: '', ...local };
	}

	private setLocal(change: Partial<Local>): void {
		this.app.saveLocalStorage(LOCAL, { ...this.local(), ...change });
	}
}

function missing(name: string): never {
	throw new Error(`There is no good "${name}" in it.`);
}

function isSame(a: Row, b: Row): boolean {
	return (Object.keys(b) as (keyof Row)[]).every(
		(name) => JSON.stringify(a[name]) === JSON.stringify(b[name]),
	);
}
