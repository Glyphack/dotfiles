// What the tests share: one request as the Kobo makes it, and what a Kobo does to pair.
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import https from 'node:https';
import { proof } from '../reading-server.mjs';

export { parseHighlights, propertiesOf } from '../reading-server.mjs';

/** One request over TLS. `token` undefined sends the secret of the paired Kobo, null sends none. */
export const request = (to, method, where, body, token, headers) =>
	new Promise((resolve, reject) => {
		const text = body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body);
		const sent = https.request(
			{ host: '127.0.0.1', port: to, method, path: where, rejectUnauthorized: false, agent: false,
				headers: { ...headers, ...(token && { authorization: `Bearer ${token}` }), ...(text !== undefined && { 'content-length': Buffer.byteLength(text) }) } },
			(answer) => {
				const chunks = [];
				answer.on('data', (chunk) => chunks.push(chunk));
				answer.on('end', () => {
					const fingerprint = answer.socket.getPeerCertificate().fingerprint256.replace(/:/g, '').toLowerCase();
					resolve({ status: answer.statusCode, etag: answer.headers.etag, fingerprint, ...JSON.parse(Buffer.concat(chunks).toString() || '{}') });
				});
			},
		);
		sent.on('error', reject);
		sent.end(text);
	});
/** What a Kobo does to pair. `type` is what you type on the computer when it asks. Returns the last answer. */
export async function pair(to, pairing, { code = 'ABCD EFGH JKMN PQRS', type = [code], fingerprint, name = 'Test Kobo' } = {}) {
	const nonce = randomBytes(16).toString('hex');
	const started = await request(to, 'POST', '/pair', { name, nonce });
	if (started.status !== 200) return started;
	const clean = code.replace(/ /g, '');
	const mine = proof('device', clean, fingerprint ?? started.fingerprint, nonce, started.nonce);
	let answer = await request(to, 'POST', '/pair/result', { nonce, proof: mine });
	for (const line of type) {
		if (answer.status !== 202) break;
		pairing.answer(line);
		answer = await request(to, 'POST', '/pair/result', { nonce, proof: mine });
	}
	if (answer.status === 200) {
		assert.equal(answer.proof, proof('server', clean, started.fingerprint, nonce, started.nonce), 'the computer proves that it knows the code');
	}
	return answer;
}
