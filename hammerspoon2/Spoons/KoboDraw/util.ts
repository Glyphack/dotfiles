// Calls fn once, seconds after the last start().
export class DelayedTimer {
	private timer: HSTimer | null = null;

	constructor(
		private seconds: number,
		private fn: () => void,
	) {}

	start(): this {
		this.stop();
		this.timer = hs.timer.doAfter(this.seconds, () => {
			this.timer = null;
			this.fn();
		});
		return this;
	}

	stop(): this {
		this.timer?.stop();
		this.timer = null;
		return this;
	}

	running(): boolean {
		return this.timer !== null;
	}
}

// The HTTP scheme with :// and the host:port of a WebSocket address, or null
// when it is not one.
function httpParts(wsUrl: string | null | undefined): [scheme: string, hostPort: string] | null {
	const match = /^(wss?):\/\/([^/?]+)/.exec(wsUrl ?? "");
	if (!match) return null;
	return [match[1] === "wss" ? "https://" : "http://", match[2]];
}

export const Util = {
	log(...parts: unknown[]): void {
		console.log("kobodraw:", ...parts);
	},

	// A new object with the entries of base, overridden by those of extra that
	// hold a value.
	merged<T extends object>(base: T, extra?: Partial<T> | null): T {
		const out = { ...base } as Record<string, unknown>;
		for (const [key, value] of Object.entries(extra ?? {})) {
			if (value != null) out[key] = value;
		}
		return out as T;
	},

	// A canvas color from a color object or a hex string. Anything else is black.
	toColor(value: unknown): HSCanvasColor {
		if (Util.isTable(value)) return value as HSCanvasColor;
		if (typeof value === "string") return { hex: value, alpha: 1 };
		return { hex: "#000000", alpha: 1 };
	},

	// Appends the items of a list to the end of another.
	append<T>(list: T[], items: readonly T[]): void {
		for (const item of items) list.push(item);
	},

	// The hub's HTTP base from its WebSocket address.
	httpBase(wsUrl: string | null | undefined): string | null {
		const parts = httpParts(wsUrl);
		if (!parts) return null;
		return parts[0] + parts[1];
	},

	// The hub's live page base from its WebSocket address. It always uses
	// localhost, so the page keeps one origin and the token it saved there.
	liveBase(wsUrl: string | null | undefined): string | null {
		const parts = httpParts(wsUrl);
		if (!parts) return null;
		const base = `${parts[0]}localhost`;
		const port = /:(\d+)$/.exec(parts[1]);
		if (!port) return base;
		return `${base}:${port[1]}`;
	},

	// True for an HTTP status code from 200 to 299.
	isSuccess(code: unknown): boolean {
		return typeof code === "number" && code >= 200 && code < 300;
	},

	// Brings Hammerspoon to the front so a dialog gets the keyboard, then runs
	// fn. fn gets a function to call once the dialog is answered, which gives
	// the front back to the app that had it.
	inFront(fn: (done: () => void) => void): void {
		const previous = hs.application.frontmost();
		hs.application.fromPID(hs.appinfo.pid)?.setFrontmost();
		fn(() => {
			previous?.activate();
		});
	},

	// A string from the network made safe to show: control characters become
	// spaces, the ends are trimmed and it is cut to limit characters. null when
	// value is not a string or nothing is left.
	cleanText(value: unknown, limit?: number): string | null {
		if (typeof value !== "string") return null;
		const text = value.replace(/[\u0000-\u001f\u007f]/g, " ").trim();
		if (text === "") return null;
		if (limit == null) return text;
		const characters = Array.from(text);
		if (characters.length <= limit) return text;
		return characters.slice(0, limit).join("");
	},

	// True for an object or a list, not for null.
	isTable(value: unknown): value is Record<string, unknown> {
		return typeof value === "object" && value !== null;
	},

	// A number, or the number a string spells. null for anything else.
	toNumber(value: unknown): number | null {
		if (typeof value === "number") return value;
		if (typeof value !== "string" || value.trim() === "") return null;
		const n = Number(value);
		return Number.isNaN(n) ? null : n;
	},
};
