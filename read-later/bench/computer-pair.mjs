// Pairing the Kobo with the reading server, in the real KOReader: what works, and what must not.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import https from 'node:https';
import os from 'node:os';
import path from 'node:path';
import { pair, secrets, startKobo, terminal } from './computer-lib.mjs';
import { VAULT, freshVault, read, write } from './lib.mjs';
import { SENTENCE, houses } from './articles.mjs';

let failed = 0;
const check = (what, ok, detail = '') => {
	if (!ok) failed++;
	console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${ok ? '' : ` ${typeof detail === 'string' ? detail : JSON.stringify(detail)}`}`);
};
const A = 'https://example.com/houses';
const MARKS = 'Reading/Highlights/The Houses-highlights.md';
const count = (text, part) => text.split(part).length - 1;
const marks = () => (fs.existsSync(path.join(VAULT, MARKS)) ? read(MARKS) : '');
/** One request to an address, as anybody on the network can make it. */
const raw = (base, where, headers = {}) =>
	new Promise((resolve) => {
		https.get(`${base}${where}`, { rejectUnauthorized: false, agent: false, headers }, (answer) => {
			answer.resume();
			answer.on('end', () => resolve(answer.statusCode));
		}).on('error', () => resolve(0));
	});

freshVault();
write('Reading/Inbox/The Houses.md', houses(A, 'The Houses'));
const kobo = await startKobo();
const highlight = async (house, text) => {
	await kobo.do('open', { url: A });
	await kobo.do('highlight', { from: SENTENCE(house), to: SENTENCE(house), note: text });
	await kobo.do('close');
};
try {
	console.log('\nbefore pairing');
	await kobo.do('side', { side: 'computer' });
	let { rows } = await kobo.do('settings_rows');
	check('the menu of this mode offers Pair, and no token', rows.startsWith('Pair with your computer | Check the connection |') && !rows.includes('Access token'), rows);
	const { server } = await kobo.do('address', {});
	check('somebody without a secret gets nothing', (await raw(server, '/inbox')) === 401 && (await raw(server, '/inbox', { authorization: `Bearer ${'0'.repeat(64)}` })) === 401);
	let refused = await kobo.do('pair_start', { base: server });
	check('pairing is not open: refused', refused.refused === 'closed', refused);
	await kobo.do('side', { side: 'api' });

	console.log('\na wrong code, and no');
	let result = await pair(kobo, { type: () => ['AAAA AAAA AAAA AAAA', 'BBBB BBBB BBBB BBBB', 'CCCC CCCC CCCC CCCC'] });
	check('three wrong codes: not paired', !result.paired && result.side === 'api' && /not the one shown here/.test(result.shown), result);
	check('the terminal says so, and never the code of the Kobo', /That is not the code/.test(result.said) && !result.said.includes(result.code));
	result = await pair(kobo, { type: () => [''] });
	check('Enter on the computer: refused there', !result.paired && /refused on the computer/.test(result.shown), result);

	console.log('\npairing');
	result = await pair(kobo);
	check('the Kobo found the computer by itself and showed a code', /^[0-9A-Z]{4}( [0-9A-Z]{4}){3}$/.test(result.code ?? ''), result);
	check('paired, and this mode is chosen by itself', result.paired && result.side === 'computer' && /Paired with/.test(result.shown), result);
	check('the terminal: paired, without the code', /Paired\./.test(result.said) && !result.said.includes(result.code), result.said);
	({ rows } = await kobo.do('settings_rows'));
	check('the menu says paired', rows.startsWith('Pair with your computer: paired |'), rows);
	const kept = fs.readFileSync(path.join(secrets(), 'devices.json'), 'utf8');
	check('the computer keeps one Kobo, by a hash', JSON.parse(kept).length === 1 && /"hash": "[0-9a-f]{64}"/.test(kept));
	check('its files are for you only', ['key.pem', 'devices.json'].every((name) => (fs.statSync(path.join(secrets(), name)).mode & 0o777) === 0o600) && (fs.statSync(secrets()).mode & 0o777) === 0o700);
	await kobo.asked();
	let sync = await kobo.do('sync');
	check('the first sync brings the article', sync.ok && (await kobo.do('has', { url: A })).yes, sync);
	const log = await kobo.asked();
	check('with one request', log.length === 1 && log[0].path === '/inbox' && log[0].status === 200, log.map((r) => `${r.method} ${r.path} ${r.status}`));
	await highlight(3, 'first');
	sync = await kobo.do('sync');
	check('a highlight reaches the vault', sync.ok && count(marks(), 'first\n') === 1, marks());

	console.log('\nboth sides start again');
	await kobo.restart();
	await highlight(4, 'second');
	sync = await kobo.do('sync');
	check('still paired, nothing to do again', sync.ok && count(marks(), 'second\n') === 1, sync);

	console.log('\nthe computer has another address');
	const dead = 'https://127.0.0.1:9';
	await kobo.do('address', { base: dead });
	await highlight(5, 'third');
	sync = await kobo.do('sync');
	const now = await kobo.do('address', {});
	check('found again by its certificate, and the sync works', sync.ok && count(marks(), 'third\n') === 1 && now.base === now.server, { sync, now });

	console.log('\nanother computer at the same address');
	const other = fs.mkdtempSync(path.join(os.tmpdir(), 'other-'));
	execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', `${other}/key.pem`, '-out', `${other}/cert.pem`, '-days', '2', '-subj', '/CN=reading-server'], { stdio: 'ignore' });
	const heard = [];
	const impostor = https.createServer({ key: fs.readFileSync(`${other}/key.pem`), cert: fs.readFileSync(`${other}/cert.pem`) }, (request, response) => {
		heard.push(`${request.method} ${request.url} ${request.headers.authorization ?? ''}`);
		response.end('{"waiting":[],"articles":[]}');
	});
	await new Promise((done) => impostor.listen(0, '127.0.0.1', done));
	await kobo.do('address', { base: `https://127.0.0.1:${impostor.address().port}` });
	await highlight(6, 'fourth');
	sync = await kobo.do('sync');
	check('it is told nothing, and the Kobo goes back to its own computer', heard.length === 0 && sync.ok && count(marks(), 'fourth\n') === 1, { heard: heard.length, sync });
	// The same with the real computer off the network.
	await kobo.do('address', { base: `https://127.0.0.1:${impostor.address().port}` });
	const window = terminal('kobos');
	await window.ended;
	const [id] = window.said.split(' ');
	await kobo.do('find_off');
	await highlight(7, 'fifth');
	sync = await kobo.do('sync');
	check('alone with the other one: nothing is sent, and the Kobo says why', heard.length === 0 && !sync.ok && /not the one this e-reader is paired with/.test(sync.said + sync.problems), { heard: heard.length, sync });
	check('the highlight is not in the vault yet', count(marks(), 'fifth\n') === 0);
	impostor.close();
	fs.rmSync(other, { recursive: true });
	await kobo.do('find_on');
	sync = await kobo.do('sync');
	check('and arrives when the real one is back', sync.ok && count(marks(), 'fifth\n') === 1, sync);

	console.log('\nthe other modes');
	await kobo.do('wifi', { on: false });
	await highlight(8, 'sixth');
	await kobo.do('side', { side: 'api' });
	({ rows } = await kobo.do('settings_rows'));
	check('API has its own settings, and no Pair', rows.startsWith('Access token: not set |') && !rows.includes('Pair'), rows);
	await kobo.do('side', { side: 'api' });
	await kobo.do('side', { side: 'computer' });
	await kobo.do('wifi', { on: true });
	sync = await kobo.do('sync');
	check('what was not sent before the change is sent after it', sync.ok && count(marks(), 'sixth\n') === 1, sync);

	console.log('\nforgotten on the computer');
	const forget = terminal('forget', id);
	await forget.ended;
	check('forget says so', /not paired any more/.test(forget.said), forget.said);
	await highlight(9, 'seventh');
	sync = await kobo.do('sync');
	check('the Kobo is refused and told to pair again', !sync.ok && /Pair it again/.test(sync.said + sync.problems), sync);
	result = await pair(kobo);
	sync = await kobo.do('sync');
	check('paired again: the highlight that waited arrives, once', result.paired && sync.ok && count(marks(), 'seventh\n') === 1, { result, sync });
	check('every highlight once', ['first', 'second', 'third', 'fourth', 'fifth', 'sixth', 'seventh'].every((text) => count(marks(), `${text}\n`) === 1), marks());
} catch (error) {
	failed++;
	console.log(`FAIL it stopped: ${error.stack}`);
} finally {
	await kobo.stop?.();
}
console.log(failed ? `\n${failed} FAILED` : '\nall ok');
process.exit(failed ? 1 : 0);
