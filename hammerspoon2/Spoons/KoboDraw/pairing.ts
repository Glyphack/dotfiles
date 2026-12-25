import type { HubMessage } from "./connection";
import { Util } from "./util";

const TEXT_LIMIT = 64;
const ERROR_LIMIT = 300;
const PAIR_BUTTON = "Pair";
const DECLINE_BUTTON = "Not now";
const ASK_TEXT = "Type the code the tablet shows.";
const ALERT_SECONDS = 4;

export interface PairRequest {
	id: string;
	name: string;
	addr: string;
	error: string | null;
	answered?: boolean;
	typed?: string;
	result?: string;
}

type PairAnswer = { code: string } | { decline: true };

function now(): number {
	return Math.floor(Date.now() / 1000);
}

// The prompt on the Mac for a tablet that asks to pair. The tablet shows a
// one-time code, the person at the Mac types it into the prompt, and the hub
// checks it with the tablet. A pair_request from the hub opens the prompt and
// pair_done says how the request ended.
export class Pairing {
	// The requests seen and not ended, by id.
	requests = new Map<string, PairRequest>();
	// The id whose prompt is open or about to open.
	open: string | null = null;
	// The id of a request that arrived meanwhile.
	queued: string | null = null;
	// When pairing, opened from this Mac, closes again, in unix seconds.
	openUntil: number | null = null;
	stopped = false;

	// send sends a message to the hub and returns false when the hub is not
	// connected.
	constructor(public send: (msg: HubMessage) => boolean) {}

	// The hub accepts pairing requests for this many seconds from now.
	opened(seconds: number): void {
		this.openUntil = now() + seconds;
	}

	closed(): void {
		this.openUntil = null;
	}

	// How many seconds pairing stays open, or null when it is not open.
	secondsLeft(): number | null {
		const left = this.openUntil === null ? 0 : this.openUntil - now();
		return left > 0 ? left : null;
	}

	// A pair_request from the hub. Opens a prompt unless one is open for the
	// same request, or this Mac already answered it and the hub reports no
	// error. A request that arrives while another prompt is open waits for it.
	request(msg: HubMessage): void {
		if (this.stopped || typeof msg.id !== "string" || msg.id === "") return;
		const req: PairRequest = this.requests.get(msg.id) ?? { id: msg.id, name: "", addr: "", error: null };
		this.requests.set(msg.id, req);
		req.name = Util.cleanText(msg.name, TEXT_LIMIT) ?? "A tablet";
		req.addr = Util.cleanText(msg.addr, TEXT_LIMIT) ?? "unknown address";
		req.error = Util.cleanText(msg.error, ERROR_LIMIT);
		if (this.open === req.id) return;
		if (req.answered && !req.error) return;
		if (this.open !== null) {
			this.queued = req.id;
			return;
		}
		this.schedule(req);
	}

	// Opens the prompt for req on a later turn of the run loop. The prompt
	// blocks until it is answered, so it never runs inside the websocket
	// callback.
	schedule(req: PairRequest): void {
		this.open = req.id;
		hs.timer.doAfter(0, () => this.prompt(req));
	}

	// Shows the prompt in front of every window, then opens the next one.
	prompt(req: PairRequest): void {
		Util.inFront((giveBack) => {
			this.askUntilAnswered(req, () => {
				giveBack();
				this.open = null;
				this.next();
			});
		});
	}

	// Asks for a code or a decline, then sends the text as typed and calls
	// done. The hub checks the format and returns an error with the request.
	// Nothing is sent when the request ended while the prompt was open.
	askUntilAnswered(req: PairRequest, done: () => void): void {
		if (this.stopped || req.result) {
			done();
			return;
		}
		this.ask(req, req.error, req.typed ?? "", (button, text) => {
			if (!this.stopped && !req.result) {
				if (button === PAIR_BUTTON) {
					req.typed = text;
					this.answer(req, { code: text });
				} else {
					this.answer(req, { decline: true });
				}
			}
			done();
		});
	}

	// One prompt. callback gets the button pressed and the text typed. Return
	// presses Pair.
	ask(req: PairRequest, hint: string | null, typed: string, callback: (button: string, text: string) => void): void {
		const buttons = [PAIR_BUTTON, DECLINE_BUTTON];
		hs.ui
			.textPrompt(`${req.name} (${req.addr}) wants to pair`)
			.informativeText(hint ? `${hint}\n\n${ASK_TEXT}` : ASK_TEXT)
			.defaultText(typed)
			.buttons(buttons)
			.onButton((index, text) => callback(buttons[index], text))
			.show();
	}

	// Sends pair_answer with either answer.code or answer.decline. When the hub
	// is not connected the request stays unanswered, so the hub's next
	// pair_request for it opens the prompt again.
	answer(req: PairRequest, answer: PairAnswer): void {
		if (this.send({ t: "pair_answer", id: req.id, ...answer })) {
			req.answered = true;
			req.error = null;
			return;
		}
		Util.log("pairing answer not sent: the hub is not connected");
		hs.ui.alert("kobodraw: the hub is not connected, pairing answer not sent").duration(ALERT_SECONDS).show();
	}

	// Opens the prompt for a request that arrived while another prompt was
	// open, when that request has not ended.
	next(): void {
		const req = this.queued === null ? undefined : this.requests.get(this.queued);
		this.queued = null;
		if (!req || req.result || this.stopped) return;
		this.schedule(req);
	}

	// A pair_done from the hub: marks the request as ended and shows how, in
	// the hub's words. An older hub sends no text: then the result shows.
	done(msg: HubMessage): void {
		this.closed();
		const req = typeof msg.id === "string" ? this.requests.get(msg.id) : undefined;
		const result = Util.cleanText(msg.result, TEXT_LIMIT) ?? "unknown";
		if (req) {
			req.result = result;
			this.requests.delete(req.id);
		}
		const name = Util.cleanText(msg.name, TEXT_LIMIT) ?? req?.name ?? "the tablet";
		const text = Util.cleanText(msg.text, ERROR_LIMIT) ?? `Pairing with ${name} ended: ${result}`;
		Util.log(text);
		hs.ui.alert(text).duration(ALERT_SECONDS).show();
	}

	// Opens no more prompts. A prompt already on screen stays until it is
	// answered, and its answer is not sent.
	stop(): void {
		this.stopped = true;
	}
}
