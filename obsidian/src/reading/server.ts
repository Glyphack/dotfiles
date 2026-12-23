/** The mailbox between Obsidian and the Kobo. It holds the Inbox and what the Kobo did. */
import type { RequestUrlParam, RequestUrlResponse } from 'obsidian';
import { Highlight, letters } from './highlights';
import { parseUrl } from './links';
import { comparable } from './passage';

type SendRequest = (request: RequestUrlParam) => Promise<RequestUrlResponse>;

export interface Account {
	address: string;
	token: string;
}

/** Something the Kobo or the iOS Shortcut did. */
export interface Message {
	id: number;
	kind: string;
	/** The address of the article, or empty. */
	article: string;
	body: Record<string, unknown>;
	at: string;
}

/** An article as the server lists it, without its text. */
export interface Row {
	url: string;
	title: string;
	author: string;
	site: string;
	note: string;
	highlights: Highlight[];
	progress: number;
	/** ISO time, or empty. */
	progress_at: string;
	updated_at: string;
}

/**
 * Puts the messages about one thing together, the oldest first. The last one
 * says how it is now. Applied one by one a second time, an older note would
 * look like something new.
 */
export function joinMessages(messages: Message[]): Message[][] {
	const groups = new Map<string, Message[]>();
	for (const message of messages) {
		const thing = thingOf(message);
		groups.set(thing, [...(groups.get(thing) ?? []), message]);
	}
	return [...groups.values()];
}

function thingOf({ id, kind, article, body }: Message): string {
	const { text, context, file } = body ?? {};
	const plain = (value: unknown) => (typeof value === 'string' ? value : '');
	const passage = [comparable(plain(text)), letters(plain(context))];
	switch (kind) {
		case 'highlight':
		case 'unhighlight':
			return JSON.stringify(['highlight', article, ...passage]);
		case 'book_highlight':
			return JSON.stringify([kind, file, ...passage]);
		case 'article_note':
			return JSON.stringify([kind, article]);
		default:
			return String(id);
	}
}

/** The notes in these messages, and the ones they replaced. */
export function notesIn(messages: Message[]): string[] {
	return messages
		.flatMap(({ kind, body }) => [body.was, kind === 'article_note' ? body.text : body.note])
		.filter((note) => typeof note === 'string');
}

/** The server does not take this one article. The others can go on. */
export class Refused extends Error {}

export class ReadingServer {
	private readonly address: string;

	constructor(
		private readonly account: Account,
		private readonly request: SendRequest,
	) {
		const url = parseUrl(account.address);
		const isLocal = url?.hostname === '127.0.0.1';
		if (!url || (url.protocol !== 'https:' && !isLocal)) {
			throw new Error('The address of the server must start with https://');
		}
		this.address = url.origin + url.pathname.replace(/\/+$/, '');
	}

	/** What waits for Obsidian, the oldest first. More can wait behind it. */
	messages(): Promise<Message[]> {
		return this.list<Message>('messages');
	}

	articles(): Promise<Row[]> {
		return this.list<Row>('articles');
	}

	async putArticle(article: Row & { html: string }): Promise<void> {
		await this.change('PUT', '/article', article);
	}

	async deleteArticle(url: string): Promise<void> {
		await this.change('DELETE', `/article?url=${encodeURIComponent(url)}`);
	}

	async deleteMessages(ids: number[]): Promise<void> {
		await this.change('DELETE', '/messages', { ids });
	}

	private async list<T>(name: string): Promise<T[]> {
		const list = (await this.ask('GET', `/${name}`))[name];
		return Array.isArray(list) ? (list as T[]) : notTheServer();
	}

	private async change(method: string, path: string, body?: object): Promise<void> {
		if ((await this.ask(method, path, body)).ok !== true) {
			notTheServer();
		}
	}

	private async ask(method: string, path: string, body?: object): Promise<Record<string, unknown>> {
		const response = await this.request({
			url: this.address + path,
			method,
			headers: { Authorization: `Bearer ${this.account.token}` },
			throw: false,
			...(body && { contentType: 'application/json', body: JSON.stringify(body) }),
		});
		const { status } = response;
		if (status === 401) {
			throw new Error('The server does not accept the token.');
		}
		const answer = jsonOf(response);
		if (status === 400 || status === 413) {
			throw new Refused(typeof answer?.error === 'string' ? answer.error : `Error ${status}`);
		}
		if (status >= 300) {
			throw new Error(`The server answers with error ${status}.`);
		}
		return answer ?? notTheServer();
	}
}

function jsonOf(response: RequestUrlResponse): Record<string, unknown> | null {
	try {
		return response.json as Record<string, unknown> | null;
	} catch {
		return null;
	}
}

/** The sign-in page of a Wi-Fi network for example, which answers everything. */
function notTheServer(): never {
	throw new Error('Something else than the server answers at its address.');
}
