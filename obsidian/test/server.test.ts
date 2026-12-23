import type { RequestUrlParam, RequestUrlResponse } from 'obsidian';
import { describe, expect, it } from 'vitest';
import { Message, ReadingServer, Refused, joinMessages, notesIn } from '../src/reading/server';

const TOKEN = 'a made up token';

function server(status: number, body: string, address = 'https://a.com/reading/') {
	const requests: RequestUrlParam[] = [];
	const request = async (param: RequestUrlParam) => {
		requests.push(param);
		// Obsidian parses the answer only when you ask for it.
		return Object.defineProperty({ status }, 'json', {
			get: () => JSON.parse(body) as unknown,
		}) as RequestUrlResponse;
	};
	return { requests, server: new ReadingServer({ address, token: TOKEN }, request) };
}

describe('ReadingServer', () => {
	it('sends the token to a safe address only', () => {
		const make = (address: string) => server(200, '{}', address).server;
		expect(() => make('https://a.com')).not.toThrow();
		expect(() => make('http://127.0.0.1:8790')).not.toThrow();
		for (const address of ['http://a.com', 'http://127.0.0.1.a.com', 'a.com', 'ftp://127.0.0.1']) {
			expect(() => make(address), address).toThrow('https://');
		}
	});

	it('asks what the contract says', async () => {
		const { requests, server: reading } = server(200, '{"ok":true,"messages":[]}');
		expect(await reading.messages()).toEqual([]);
		await reading.deleteArticle('https://b.com/?a=1&b=é');
		await reading.deleteMessages([1, 2]);
		expect(requests.map(({ method, url, body }) => [method, url, body])).toEqual([
			['GET', 'https://a.com/reading/messages', undefined],
			['DELETE', 'https://a.com/reading/article?url=https%3A%2F%2Fb.com%2F%3Fa%3D1%26b%3D%C3%A9', undefined],
			['DELETE', 'https://a.com/reading/messages', '{"ids":[1,2]}'],
		]);
		expect(requests[0]!.headers).toEqual({ Authorization: `Bearer ${TOKEN}` });
	});

	it.each([
		['a wrong token', 401, '{"error":"x"}', 'token'],
		['a sign-in page', 200, '<html>Welcome</html>', 'Something else'],
		['another server', 200, '{"hello":1}', 'Something else'],
		['a list that is not one', 200, '{"messages":{}}', 'Something else'],
		['null', 200, 'null', 'Something else'],
		['a server in trouble', 500, '{"error":"x"}', 'error 500'],
		['a page of a proxy', 502, '<html>', 'error 502'],
	])('fails on %s', async (_, status, body, message) => {
		const { server: reading } = server(status, body);
		await expect(reading.messages()).rejects.toThrow(message);
		await expect(reading.deleteMessages([1])).rejects.toThrow(message);
	});

	it('tells a refused article from a failure', async () => {
		const article = { url: 'https://b.com' } as never;
		await expect(server(413, '{"error":"Too large."}').server.putArticle(article)).rejects.toThrow(
			new Refused('Too large.'),
		);
		await expect(server(500, '{}').server.putArticle(article)).rejects.not.toBeInstanceOf(Refused);
	});
});

describe('joinMessages', () => {
	const URL = 'https://b.com/';
	const message = (id: number, kind: string, body: Record<string, unknown>, article = URL): Message => ({
		id,
		kind,
		article,
		body,
		at: '2026-12-23T10:00:00Z',
	});
	const ids = (messages: Message[]) => joinMessages(messages).map((group) => group.map(({ id }) => id));

	it('puts together what is about one thing, where it came first', () => {
		expect(
			ids([
				message(1, 'highlight', { text: 'set', context: 'They set it.', note: 'one', was: '' }),
				message(2, 'highlight', { text: 'set', context: 'A set.' }),
				message(3, 'article_note', { text: 'x' }),
				message(4, 'progress', { value: 0.1 }),
				message(5, 'highlight', { text: ' set', context: 'They set it', note: 'two', was: 'one' }),
				message(6, 'progress', { value: 0.2 }),
				message(7, 'article_note', { text: 'y' }),
				message(8, 'article_note', { text: 'y' }, 'https://c.com/'),
				message(9, 'unhighlight', { text: 'set', context: 'They set it.' }),
				message(10, 'book_highlight', { file: 'a.epub', text: 'set', context: '' }, ''),
				message(11, 'book_highlight', { file: 'b.epub', text: 'set', context: '' }, ''),
				message(12, 'book_highlight', { file: 'a.epub', text: 'set', context: '' }, ''),
				message(13, 'save_link', { url: URL }, ''),
				message(14, 'highlight', null as never),
			]),
		).toEqual([[1, 5, 9], [2], [3, 7], [4], [6], [8], [10, 12], [11], [13], [14]]);
	});

	it('knows every note in them', () => {
		expect(
			notesIn([
				message(1, 'highlight', { note: 'one', was: '' }),
				message(2, 'highlight', { note: 'two', was: 'one' }),
				message(3, 'article_note', { text: 'three' }),
			]),
		).toEqual(['', 'one', 'one', 'two', 'three']);
	});
});
