import { JsonReader } from "./json";
import type { Headers, LocalToken } from "./token";
import { Util } from "./util";

// Called with the HTTP status and body, code 0 and the reason when the
// request was not sent, or code -1 when the hub did not answer.
export type ApiCallback = (code: number, body: string) => void;

// A paired tablet. added is in unix seconds.
export interface Tablet {
	id: string;
	name: string;
	added: number;
	connected: boolean;
}

const BODY_LIMIT = 200;
const UPLOAD_SECONDS = 60;

// hs.http sends a body only as text, so bytes go out from a file with curl.
// The headers go in through its input, since other users of this Mac can see
// a program's arguments.
async function sendBytes(url: string, method: string, body: Uint8Array, headers: Headers): Promise<[code: number, body: string]> {
	const file = hs.fs.tempFile("kobodraw");
	if (!file) return [-1, `cannot make a temporary file: ${hs.fs.lastError?.message}`];
	try {
		if (!file.writeBytes(body)) return [-1, `cannot write ${file.path}`];
		const args = ["-sS", "-X", method, "-H", "@-", "--data-binary", `@${file.path}`, "-w", "\n%{http_code}", url];
		const input = Object.entries(headers).map(([name, value]) => `${name}: ${value}\n`).join("");
		const { stdout } = await hs.task.runAsync("/usr/bin/curl", args, { input, timeout: UPLOAD_SECONDS });
		const end = stdout.lastIndexOf("\n");
		return [Number(stdout.slice(end + 1)), stdout.slice(0, end)];
	} catch (error) {
		const { stderr, message } = error as { stderr?: string; message?: string };
		return [-1, stderr?.trim() || String(message)];
	} finally {
		file.close();
		file.remove();
	}
}

function backgroundPath(noteId: string): string {
	return `/api/notes/${HubApi.escape(noteId)}/background`;
}

// Requests to the hub's /api routes on this Mac. Each request carries the
// local token as Authorization: Bearer.
export class HubApi {
	// base is the hub's HTTP address, null when it is not known.
	constructor(
		public base: string | null,
		public token: LocalToken,
	) {}

	// A path segment with every character outside letters, digits and -._~
	// percent-encoded.
	static escape(segment: unknown): string {
		return encodeURIComponent(String(segment)).replace(
			/[!'()*]/g,
			(c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`,
		);
	}

	// Plain words for a request that did not succeed.
	static failure(code: unknown, body?: string | null): string {
		if (code === 0) return String(body);
		if (typeof code !== "number" || code < 0) return `the hub did not answer${body ? ` (${body})` : ""}`;
		if (code === 401) return "the hub refused the local token";
		const text = (body ?? "").slice(0, BODY_LIMIT);
		if (text === "") return `the hub answered ${code}`;
		return `the hub answered ${code}: ${text}`;
	}

	// The callback always runs later, never inside this call.
	request(method: string, path: string, body: string | Uint8Array | null, contentType: string | null, callback: ApiCallback): void {
		const [headers, err] = this.base
			? this.token.headers(contentType ? { "Content-Type": contentType } : null)
			: [null, "the hub's address is not known"];
		if (!headers) {
			hs.timer.doAfter(0, () => callback(0, err ?? ""));
			return;
		}
		const url = this.base + path;
		if (body instanceof Uint8Array) {
			sendBytes(url, method, body, headers).then(([code, answer]) => callback(code, answer));
			return;
		}
		const all = { ...headers, "Cache-Control": "no-cache" };
		// doRequest sends the word "null" when it has no body, and macOS refuses a GET with a body.
		const sent = method === "GET" ? hs.http.get(url, all) : hs.http.doRequest(url, method, body ?? "", all);
		sent.then((answer) => callback(answer.status, answer.body));
	}

	get(path: string, callback: ApiCallback): void {
		this.request("GET", path, null, null, callback);
	}

	post(path: string, body: string | Uint8Array, contentType: string | null, callback: ApiCallback): void {
		this.request("POST", path, body, contentType, callback);
	}

	delete(path: string, callback: ApiCallback): void {
		this.request("DELETE", path, null, null, callback);
	}

	// Asks for the paired tablets. callback gets the list, or null and the
	// reason.
	tablets(callback: (list: Tablet[] | null, error?: string) => void): void {
		this.get("/api/tablets", (code, body) => {
			if (code !== 200) {
				callback(null, HubApi.failure(code, body));
				return;
			}
			const [list] = JsonReader.decode(body);
			if (!Array.isArray(list)) {
				callback(null, "the hub sent a tablet list that does not parse");
				return;
			}
			callback(list);
		});
	}

	// Makes the hub forget a tablet and close its connections. callback gets
	// true, or false and the reason.
	forgetTablet(id: string, callback: (forgotten: boolean, error?: string) => void): void {
		this.delete(`/api/tablets/${HubApi.escape(id)}`, (code, body) => {
			if (Util.isSuccess(code)) {
				callback(true);
				return;
			}
			if (code === 404) {
				callback(false, "the hub does not know that tablet");
				return;
			}
			callback(false, HubApi.failure(code, body));
		});
	}

	// Opens pairing on the hub for a few minutes, so a tablet may ask to pair.
	// callback gets the seconds it stays open, or null and the reason.
	armPairing(callback: (seconds: number | null, error?: string) => void): void {
		this.post("/api/pair/arm", "", null, (code, body) => {
			if (code === 200) {
				const [answer] = JsonReader.decode(body);
				callback((Util.isTable(answer) ? Util.toNumber(answer.seconds) : null) ?? 0);
				return;
			}
			if (code === 409) {
				const [answer] = JsonReader.decode(body);
				if (Util.isTable(answer) && typeof answer.error === "string") {
					callback(null, answer.error);
					return;
				}
			}
			callback(null, HubApi.failure(code, body));
		});
	}

	// Sends PNG data as a note's background.
	setBackground(noteId: string, data: Uint8Array, callback: ApiCallback): void {
		this.post(backgroundPath(noteId), data, "image/png", callback);
	}

	// Removes a note's background.
	clearBackground(noteId: string, callback: ApiCallback): void {
		this.delete(backgroundPath(noteId), callback);
	}
}
