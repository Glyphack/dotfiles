import type { LocalToken } from "./token";
import { Util } from "./util";

export type ConnectionStatus = "disconnected" | "connecting" | "connected";
export type HubMessage = Record<string, unknown>;

export interface ConnectionOptions {
	url: string | null | undefined;
	token: LocalToken;
	onMessage: (text: string) => void;
	onStatus: (status: ConnectionStatus) => void;
}

type SocketEvent = "open" | "received" | "closed" | "fail";

const RECONNECT_SECONDS = 2;

// What a read from the socket was asked for.
const READ = { handshake: 0, header: 1, length: 2, payload: 3 };
// A server proves it speaks websocket by hashing the key with this text.
const ACCEPT_SUFFIX = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const OPCODE = { text: 1, close: 8, ping: 9, pong: 10 };

function randomBytes(count: number): Uint8Array {
	return Uint8Array.from({ length: count }, () => Math.floor(Math.random() * 256));
}

// A websocket client on a plain socket. hs.http.openWebSocket fails on a
// message over 1 MiB, and a note with a lot of ink is larger than that.
class WebSocketClient {
	private socket = hs.socket.create();
	private key = hs.hashing.base64Encode(randomBytes(16));
	// The bytes the last readBytes asked for.
	private wanted = 0;
	private opcode = 0;
	private isFinal = false;
	private parts: Uint8Array[] = [];

	constructor(
		private url: string,
		private onEvent: (kind: SocketEvent, message: string) => void,
	) {}

	open(): void {
		const match = /^(wss?):\/\/(\[[^\]]+\]|[^/:?]+)(?::(\d+))?([/?].*)?$/.exec(this.url);
		if (!match) {
			this.onEvent("fail", `not a websocket address: ${this.url}`);
			return;
		}
		const [, scheme, host, port, path = "/"] = match;
		if (scheme === "wss") this.socket.enableTLS();
		this.socket.setCallback((event, _socket, data, tag) => {
			if (event === "connected") this.shakeHands(path.startsWith("?") ? `/${path}` : path);
			else if (event === "data") this.read(data as Uint8Array, tag);
			else if (event === "error") this.onEvent("fail", String(data));
			else if (event === "disconnected") this.onEvent("closed", "");
		});
		this.socket.connect(host.replace(/^\[|\]$/g, ""), Number(port ?? (scheme === "wss" ? 443 : 80)));
	}

	private shakeHands(path: string): void {
		const origin = Util.httpBase(this.url) ?? "";
		const lines = [
			`GET ${path} HTTP/1.1`,
			`Host: ${origin.replace(/^https?:\/\//, "")}`,
			"Upgrade: websocket",
			"Connection: Upgrade",
			`Sec-WebSocket-Key: ${this.key}`,
			"Sec-WebSocket-Version: 13",
			`Origin: ${origin}`,
		];
		this.socket.write(`${lines.join("\r\n")}\r\n\r\n`).readUntil("\r\n\r\n", READ.handshake);
	}

	private read(data: Uint8Array, tag: number | undefined): void {
		if (tag === READ.handshake) {
			const answer = hs.socket.decodeText(data, true) ?? "";
			const accept = /^sec-websocket-accept:[ \t]*(\S+)/im.exec(answer)?.[1];
			const expected = hs.hashing.base64Encode(hs.hashing.digest("SHA1", this.key + ACCEPT_SUFFIX));
			if (!/^HTTP\/1\.1 101\b/.test(answer) || accept !== expected) {
				this.socket.destroy();
				this.onEvent("fail", `no websocket there: ${answer.split("\r\n")[0]}`);
				return;
			}
			this.readBytes(2, READ.header);
			this.onEvent("open", "");
			return;
		}
		// A closing hub gives the last read whatever is left, even when it is
		// less than asked for.
		if (data.length < this.wanted) return;
		if (tag === READ.header) {
			this.isFinal = (data[0] & 0x80) !== 0;
			this.opcode = data[0] & 0x0f;
			const length = data[1] & 0x7f;
			if (length === 126) this.readBytes(2, READ.length);
			else if (length === 127) this.readBytes(8, READ.length);
			else this.readPayload(length);
			return;
		}
		if (tag === READ.length) {
			this.readPayload(data.reduce((length, byte) => length * 256 + byte, 0));
			return;
		}
		this.received(data);
	}

	private readPayload(length: number): void {
		// readBytes takes no length of 0.
		if (length === 0) this.received(new Uint8Array(0));
		else this.readBytes(length, READ.payload);
	}

	private readBytes(count: number, tag: number): void {
		this.wanted = count;
		this.socket.readBytes(count, tag);
	}

	// Handles one whole frame. A message may come in several frames, with
	// control frames in between.
	private received(data: Uint8Array): void {
		if (this.opcode === OPCODE.close) {
			this.sendFrame(OPCODE.close, data);
			this.socket.disconnect();
			return;
		}
		this.readBytes(2, READ.header);
		if (this.opcode === OPCODE.ping) this.sendFrame(OPCODE.pong, data);
		if (this.opcode >= OPCODE.close) return;
		this.parts.push(data);
		if (!this.isFinal) return;
		const message = new Uint8Array(this.parts.reduce((length, part) => length + part.length, 0));
		let offset = 0;
		for (const part of this.parts) {
			message.set(part, offset);
			offset += part.length;
		}
		this.parts = [];
		this.onEvent("received", hs.socket.decodeText(message, true) ?? "");
	}

	// Frames to a server must be masked.
	private sendFrame(opcode: number, data: Uint8Array): void {
		const n = data.length;
		const length = n < 126 ? [n] : n < 65536 ? [126, n >>> 8, n & 0xff] : [127, 0, 0, 0, 0, n >>> 24, (n >>> 16) & 0xff, (n >>> 8) & 0xff, n & 0xff];
		const mask = randomBytes(4);
		const start = 1 + length.length + mask.length;
		const frame = new Uint8Array(start + n);
		frame.set([0x80 | opcode, 0x80 | length[0], ...length.slice(1), ...mask]);
		for (let i = 0; i < n; i++) frame[start + i] = data[i] ^ mask[i % 4];
		this.socket.writeBytes(frame);
	}

	// Sends a message table as JSON, with every character outside ASCII
	// escaped, so each character is one byte.
	send(message: HubMessage): void {
		const text = JSON.stringify(message).replace(
			/[\u0080-\uffff]/g,
			(c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`,
		);
		this.sendFrame(OPCODE.text, Uint8Array.from(text, (c) => c.charCodeAt(0)));
	}

	close(): void {
		if (this.socket.isConnected) this.sendFrame(OPCODE.close, new Uint8Array(0));
		this.socket.destroy();
	}
}

// A websocket that reconnects every few seconds after a close or a failure
// until it is closed. The local token is read from its file before every
// connect and goes out as the first frame. heard is true once the hub sent
// something on the current socket. problem is the last problem logged, so a
// retry every few seconds logs it only once.
export class Connection {
	url: string | null | undefined;
	token: LocalToken;
	onMessage: (text: string) => void;
	onStatus: (status: ConnectionStatus) => void;
	ws: WebSocketClient | null = null;
	retry: HSTimer | null = null;
	stopped = false;
	status: ConnectionStatus = "disconnected";
	heard = false;
	problem: string | null = null;

	constructor(opts: ConnectionOptions) {
		this.url = opts.url;
		this.token = opts.token;
		this.onMessage = opts.onMessage;
		this.onStatus = opts.onStatus;
	}

	// Logs a problem unless it is the one logged last.
	report(problem: string): void {
		if (problem === this.problem) return;
		this.problem = problem;
		Util.log(problem);
	}

	setStatus(status: ConnectionStatus): void {
		if (this.status === status) return;
		this.status = status;
		this.onStatus(status);
	}

	// Reads the local token and connects. Without a token it tries again after
	// the usual pause.
	open(): void {
		if (this.stopped) return;
		this.retry = null;
		const [token, err] = this.token.read();
		if (token === null) {
			this.report(
				`${err}. The hub writes it on its first start and kobodraw-hub token prints it.` +
					` Trying again every ${RECONNECT_SECONDS} seconds.`,
			);
			this.scheduleRetry();
			return;
		}
		this.setStatus("connecting");
		this.heard = false;
		const ws = new WebSocketClient(this.url ?? "", (kind, message) => {
			if (ws !== this.ws) return;
			this.handle(kind, message, token);
		});
		this.ws = ws;
		ws.open();
	}

	// Handles one websocket event. The auth frame with token goes out first on
	// open, before anything else is sent. A socket the hub closes before it
	// sent anything most likely carried a token the hub does not use.
	handle(kind: SocketEvent, message: string, token: string): void {
		if (kind === "received") {
			this.heard = true;
			this.problem = null;
			this.onMessage(message);
			return;
		}
		if (kind === "open") {
			this.ws?.send({ t: "auth", token });
			this.setStatus("connected");
			return;
		}
		if (this.status === "connected" && !this.heard) {
			this.report(
				"the hub closed the connection before sending anything. The local token in " +
					`${this.token.path()} may not be the one the hub uses.`,
			);
		}
		this.ws = null;
		this.setStatus("disconnected");
		this.scheduleRetry();
	}

	scheduleRetry(): void {
		if (this.stopped || this.retry) return;
		this.retry = hs.timer.doAfter(RECONNECT_SECONDS, () => this.open());
	}

	// Sends a message table as JSON. Returns false when not connected.
	send(message: HubMessage): boolean {
		if (!this.ws || this.status !== "connected") return false;
		this.ws.send(message);
		return true;
	}

	close(): void {
		this.stopped = true;
		this.retry?.stop();
		this.retry = null;
		const ws = this.ws;
		this.ws = null;
		ws?.close();
		this.setStatus("disconnected");
	}
}
