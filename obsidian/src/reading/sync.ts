/**
 * Keeps the Inbox and the Kobo the same, through the server. The vault is the
 * source: the server gets the whole Inbox each time. It can stop anywhere and
 * start again: a message is deleted in the same step that brings the Inbox
 * with what it says, and applying it a second time changes nothing.
 */
import { App, Notice, Plugin, debounce, requestUrl } from 'obsidian';
import { editFile } from '../vault';
import { withTimeout } from './fetch';
import type { InboxArticle, Reading } from './index';
import { parseUrl } from './links';
import { safeMessage } from './safe';
import { Account, Message, ReadingServer, joinMessages, notesIn } from './server';

/** Between two times that you come back to Obsidian. */
const PAUSE_MS = 60000;
/** After the last article that moved: a hundred at once make one sync. */
const MOVED_MS = 5000;
/** What the server takes. */
const MAX_BYTES = 1900000;
const LOCAL = 'dots-reading-sync';

/** What only this device knows. */
interface Local {
	/** The articles that did not fit, to say it once. */
	tooLarge: string[];
	/** The failure that was shown last, until it works again. */
	failure: string;
}

export class ReadingSync {
	private readonly app: App;
	private queue: Promise<unknown> = Promise.resolve();
	/** The version of the Inbox on the server, as far as is known. */
	private there = '';
	private startedAt = 0;
	private readonly problemsPath: string;

	constructor(
		private readonly reading: Reading,
		private readonly account: () => Account | null,
		folder: string,
	) {
		this.app = reading.app;
		this.problemsPath = `${folder}/Sync problems.md`;
	}

	/** An article came into Inbox, Later or Archive, or moved between them. */
	readonly soon = debounce(() => void this.auto((account) => this.sync(account)), MOVED_MS, true);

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
		const onBack = () => {
			if (Date.now() - this.startedAt > PAUSE_MS) {
				void this.auto((account) => this.sync(account));
			}
		};
		plugin.registerDomEvent(window, 'focus', onBack);
		// The computer tells of another app in front with blur, the phone with hidden.
		plugin.registerDomEvent(window, 'blur', () => {
			if (!document.hasFocus()) {
				void this.leave();
			}
		});
		plugin.registerDomEvent(document, 'visibilitychange', () => {
			if (document.hidden) {
				void this.leave();
			} else {
				onBack();
			}
		});
		// Obsidian waits for this, but not longer than three seconds.
		plugin.registerEvent(
			this.app.workspace.on('quit', (tasks) => tasks.addPromise(this.leave())),
		);
		onBack();
	}

	/** There is little time, so one request: only the Inbox, and only when it changed. */
	private async leave(): Promise<void> {
		await this.reading.savePositions();
		await this.auto((account) => this.inOrder(() => this.upload(this.server(account))));
	}

	/** Without you asking: silent when it works, and the same failure is shown once. */
	private async auto(work: (account: Account) => Promise<void>): Promise<void> {
		const account = this.account();
		if (!account || !navigator.onLine) {
			return;
		}
		try {
			await work(account);
		} catch (error) {
			const failure = error instanceof Error ? error.message : String(error);
			if (this.local().failure !== failure) {
				this.setLocal({ failure });
				new Notice(`Reading does not sync: ${failure}`);
			}
		}
	}

	private sync(account: Account): Promise<void> {
		this.startedAt = Date.now();
		return this.inOrder(() => this.run(account));
	}

	/** Never two at the same time. */
	private inOrder(work: () => Promise<void>): Promise<void> {
		const result = this.queue.then(work);
		this.queue = result.catch(() => undefined);
		return result;
	}

	private server(account: Account): ReadingServer {
		return new ReadingServer(account, (request) => withTimeout(requestUrl(request)));
	}

	private async run(account: Account): Promise<void> {
		const server = this.server(account);
		const { version, messages } = await server.messages();
		this.there = version;
		await this.applyAll(messages);
		this.reading.showPositions();
		await this.upload(server, messages[messages.length - 1]?.id);
		this.setLocal({ failure: '' });
	}

	// From the server

	private async applyAll(messages: Message[]): Promise<void> {
		let problems = 0;
		for (const joined of joinMessages(messages.map(safeMessage))) {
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
				const to = needed('to');
				return reading.move(url(), to === 'later' ? 'Later' : to === 'archive' ? 'Archive' : missing('to'));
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

	/** The whole Inbox. Nothing is sent when no messages were applied and the server has this version. */
	private async upload(server: ReadingServer, applied = 0): Promise<void> {
		const inbox = await this.reading.inbox();
		const version = versionOf(JSON.stringify(inbox));
		if (applied || version !== this.there) {
			await server.putInbox(await this.articles(inbox), version, applied);
			this.there = version;
		}
	}

	/** As JSON. When it is too much for the server, the largest articles stay out. */
	private async articles(inbox: InboxArticle[]): Promise<string> {
		const articles = [];
		for (const { text, ...article } of inbox) {
			const html = await this.reading.html(text);
			if (html) {
				const json = JSON.stringify({ ...article, html });
				articles.push({ article, json, bytes: new TextEncoder().encode(json).length + 1 });
			}
		}
		let total = articles.reduce((sum, { bytes }) => sum + bytes, 0) + 1;
		const tooLarge = new Set<string>();
		for (const { article, bytes } of [...articles].sort((a, b) => b.bytes - a.bytes)) {
			if (total <= MAX_BYTES) {
				break;
			}
			total -= bytes;
			tooLarge.add(article.url);
			if (!this.local().tooLarge.includes(article.url)) {
				new Notice(`"${article.title}" does not go to the Kobo: the Inbox is over 1.9 MB.`, 0);
			}
		}
		this.setLocal({ tooLarge: [...tooLarge] });
		return `[${articles.filter(({ article }) => !tooLarge.has(article.url)).map(({ json }) => json).join()}]`;
	}

	// On this device

	private local(): Local {
		const local = this.app.loadLocalStorage(LOCAL) as Partial<Local> | null;
		return { tooLarge: [], failure: '', ...local };
	}

	private setLocal(change: Partial<Local>): void {
		this.app.saveLocalStorage(LOCAL, { ...this.local(), ...change });
	}
}

function missing(name: string): never {
	throw new Error(`There is no good "${name}" in it.`);
}

/** A short name for a text: another text has another one. */
function versionOf(text: string): string {
	let hash = 0x811c9dc5;
	for (let i = 0; i < text.length; i++) {
		hash = Math.imul(hash ^ text.charCodeAt(i), 0x01000193);
	}
	return `${(hash >>> 0).toString(36)}-${text.length}`;
}
