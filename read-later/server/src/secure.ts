/**
 * Who may ask: the certificate of this computer, the Kobos that are paired,
 * and pairing itself. Only Node's own crypto, and openssl once for the
 * certificate. Nothing here writes a secret or a code to a log.
 *
 * Pairing, as kobo-draw does it: the Kobo makes a code and shows it, you type
 * it here. Both sides prove that they know the code with an HMAC over the
 * certificate the Kobo saw and a random value of each side. Somebody in
 * between has another certificate, so the proofs do not match, and the code
 * itself never travels.
 */
import { execFileSync } from 'node:child_process';
import { X509Certificate, createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

/** Pairing takes requests this long after you asked for it. */
export const OPEN_MS = 180_000;
/** Wrong codes for one request, and failed requests in one opening. */
const TRIES = 3;
/** A Kobo that waits for the code asks every two seconds. After this long without, it has gone. */
const QUIET_MS = 8000;
const HEX = (length: number) => new RegExp(`^[0-9a-f]{${length}}$`);

const sha256 = (text: string) => createHash('sha256').update(text).digest();

// The folder with the secrets

/** Only you can read it. It is not in the vault and not in git. */
export function secretFolder(folder: string): string {
	fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
	fs.chmodSync(folder, 0o700);
	return folder;
}

function writeSecret(file: string, text: string): void {
	const draft = `${file}.${randomBytes(6).toString('hex')}.tmp`;
	fs.writeFileSync(draft, text, { mode: 0o600, flag: 'wx' });
	fs.renameSync(draft, file);
}

// The certificate

export interface Identity {
	key: string;
	cert: string;
	/** SHA-256 of the certificate, 64 hex characters. The Kobo keeps it and talks to nobody else. */
	fingerprint: string;
}

/** Made once, with the openssl that every Mac has. A new one means pairing again. */
export function identityIn(folder: string): Identity {
	const [key, cert] = [path.join(folder, 'key.pem'), path.join(folder, 'cert.pem')];
	if (!fs.existsSync(key) || !fs.existsSync(cert)) {
		const args = ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', cert, '-days', '3650', '-subj', '/CN=reading-server'];
		const umask = process.umask(0o077);
		try {
			execFileSync('openssl', args, { stdio: 'ignore' });
		} finally {
			process.umask(umask);
		}
	}
	fs.chmodSync(key, 0o600);
	const pem = fs.readFileSync(cert, 'utf8');
	return {
		key: fs.readFileSync(key, 'utf8'),
		cert: pem,
		fingerprint: new X509Certificate(pem).fingerprint256.replace(/:/g, '').toLowerCase(),
	};
}

// The paired Kobos

export interface Device {
	id: string;
	name: string;
	/** SHA-256 of its secret. The secret itself is only on the Kobo. */
	hash: string;
	paired: string;
}

export class Devices {
	private readonly file: string;

	constructor(folder: string) {
		this.file = path.join(folder, 'devices.json');
	}

	/** Read each time, so `forget` in another window works at once. */
	list(): Device[] {
		try {
			return JSON.parse(fs.readFileSync(this.file, 'utf8')) as Device[];
		} catch (error) {
			if ((error as NodeJS.ErrnoException).code === 'ENOENT') {
				return [];
			}
			throw error;
		}
	}

	/** The secret of a new Kobo. Given to it once, and not kept here. */
	add(name: string): string {
		const secret = randomBytes(32).toString('hex');
		const device = { id: randomBytes(4).toString('hex'), name, hash: sha256(secret).toString('hex'), paired: new Date().toISOString() };
		writeSecret(this.file, `${JSON.stringify([...this.list(), device], null, '\t')}\n`);
		return secret;
	}

	/** By name or id. Returns the ones that are gone. */
	remove(which: string): Device[] {
		const all = this.list();
		const gone = all.filter(({ id, name }) => id === which || name === which);
		if (gone.length > 0) {
			writeSecret(this.file, `${JSON.stringify(all.filter((device) => !gone.includes(device)), null, '\t')}\n`);
		}
		return gone;
	}

	/** Is this the Authorization header of a paired Kobo? Every hash is compared, each in the same time. */
	knows(authorization: string | undefined): boolean {
		const given = sha256(/^Bearer ([0-9a-f]{64})$/.exec(authorization ?? '')?.[1] ?? '');
		let known = false;
		for (const { hash } of this.list()) {
			const stored = Buffer.from(hash, 'hex');
			known = (stored.length === given.length && timingSafeEqual(stored, given)) || known;
		}
		return known;
	}
}

// Pairing

/** A name from outside, for the terminal and the list: one line of plain characters. */
export function cleanName(name: unknown): string {
	return (typeof name === 'string' ? name : '').replace(/[^\p{L}\p{N} ._'-]/gu, '').trim().slice(0, 64) || 'Kobo';
}

/** The code as typed: no spaces or dashes, I and L read as 1, O as 0. Null when it is not 16 good characters. */
export function normalizeCode(text: string): string | null {
	const code = text.replace(/[\s-]/g, '').toUpperCase().replace(/[IL]/g, '1').replace(/O/g, '0');
	return /^[0-9A-HJKMNP-TV-Z]{16}$/.test(code) ? code : null;
}

export function proof(role: 'server' | 'device', code: string, fingerprint: string, deviceNonce: string, serverNonce: string): string {
	return createHmac('sha256', code).update(`obsidian-reader pair ${role}\n${fingerprint}\n${deviceNonce}\n${serverNonce}`).digest('hex');
}

/** Why a pairing request is refused. The Kobo shows a text for each. */
export class Refused extends Error {
	constructor(readonly reason: 'closed' | 'busy' | 'wrong_code' | 'declined' | 'unknown') {
		super(`Pairing: ${reason}.`);
	}
}

interface Request {
	name: string;
	deviceNonce: string;
	serverNonce: string;
	proof?: string;
	tries: number;
	/** When the Kobo last asked. */
	seen: number;
	/** How it ended: what the Kobo gets, once. */
	result?: { proof: string; secret: string } | Refused;
}

export class Pairing {
	private openUntil = 0;
	private failures = 0;
	private request: Request | null = null;
	/** Called when a Kobo asks and the code can be typed. */
	onAsk: (name: string) => void = () => undefined;

	constructor(
		private readonly fingerprint: string,
		private readonly devices: Devices,
		private readonly name: string,
		private readonly now = Date.now,
	) {}

	open(): void {
		this.openUntil = this.now() + OPEN_MS;
		this.failures = 0;
		this.request = null;
	}

	close(): void {
		this.openUntil = 0;
		this.request = null;
	}

	isOpen(): boolean {
		return this.now() < this.openUntil;
	}

	/** Who waits for you to type the code. */
	asking(): string | null {
		return this.isOpen() && this.request?.proof && !this.request.result ? this.request.name : null;
	}

	// What the Kobo asks. Outside the three minutes nothing is answered.

	start(name: unknown, nonce: unknown): { nonce: string; seconds: number } {
		if (!this.isOpen()) {
			throw new Refused('closed');
		}
		// One Kobo at a time. One that stopped asking (Cancel was tapped there) makes room.
		if (this.request && !(this.request.result instanceof Refused) && this.now() - this.request.seen < QUIET_MS) {
			throw new Refused('busy');
		}
		if (typeof nonce !== 'string' || !HEX(32).test(nonce)) {
			throw new Refused('unknown');
		}
		this.request = { name: cleanName(name), deviceNonce: nonce, serverNonce: randomBytes(16).toString('hex'), tries: TRIES, seen: this.now() };
		return { nonce: this.request.serverNonce, seconds: Math.ceil((this.openUntil - this.now()) / 1000) };
	}

	/** The Kobo's proof, and then again and again until you typed the code. Null while it waits. */
	result(nonce: unknown, given: unknown): { proof: string; secret: string; name: string } | null {
		const { request } = this;
		// Why it was refused, also when that closed pairing.
		if (request?.result instanceof Refused && request.deviceNonce === nonce) {
			throw request.result;
		}
		if (!this.isOpen()) {
			throw new Refused('closed');
		}
		if (!request || request.deviceNonce !== nonce || typeof given !== 'string' || !HEX(64).test(given)) {
			throw new Refused('unknown');
		}
		request.seen = this.now();
		if (!request.proof) {
			request.proof = given;
			this.onAsk(request.name);
		}
		if (!request.result) {
			return null;
		}
		const { result } = request;
		this.close();
		return { ...result, name: this.name };
	}

	// What you type.

	/** Returns what to say. An empty line declines. */
	answer(line: string): 'paired' | 'again' | 'failed' | 'declined' | 'nobody' {
		const { request } = this;
		if (!request?.proof || request.result || !this.isOpen()) {
			return 'nobody';
		}
		const fail = (reason: 'wrong_code' | 'declined') => {
			request.result = new Refused(reason);
			if (++this.failures >= TRIES) {
				this.openUntil = 0;
			}
		};
		if (line.trim() === '') {
			fail('declined');
			return 'declined';
		}
		const code = normalizeCode(line);
		const expected = code && Buffer.from(proof('device', code, this.fingerprint, request.deviceNonce, request.serverNonce), 'hex');
		if (!expected || !timingSafeEqual(expected, Buffer.from(request.proof, 'hex'))) {
			if (--request.tries > 0) {
				return 'again';
			}
			fail('wrong_code');
			return 'failed';
		}
		request.result = {
			proof: proof('server', code!, this.fingerprint, request.deviceNonce, request.serverNonce),
			secret: this.devices.add(request.name),
		};
		return 'paired';
	}
}
