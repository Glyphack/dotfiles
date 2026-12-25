import type { DefineLanguage, HelperQuestion, HelperRequest } from "./helper/messages";
import { logger } from "./log";
import { onShutdown } from "./on_shutdown";

export interface DefineAction {
	/** The button text. */
	label: string;
	/** Must call done when finished. message is shown on the button for a moment. */
	fn: (word: string, done: (ok: boolean, message?: string) => void) => void;
}

export interface DefineQuery {
	text: string;
	/** Language code the text is written in, or "auto" to let Google Translate detect it. */
	source: string;
	/** Language code to translate into. */
	target: string;
}

/** The Google Translate reply. Alternatives by part of speech are under "dict". */
export interface TranslateReply {
	src?: string;
	sentences?: { trans?: string }[];
	dict?: unknown;
}

interface Translated {
	source?: string;
	text?: string;
	error?: string;
}

// Called with the id of the request, the page function the answer is for, and
// the argument of that function as JSON.
type AnswerHandler = (id: number, fn: string, argumentJson: string) => void;

interface PageMessage {
	type?: string;
	text?: unknown;
	word?: unknown;
	source?: unknown;
	seq?: number;
	index?: unknown;
	url?: unknown;
}

const PANEL_SIZE = { w: 1040, h: 640 };
const SCREEN_MARGIN = 60;
const MESSAGE_PORT = "define";
const MAX_GUESSES = 6;
const MAX_COMPLETIONS = 12;
const MAX_NOT_FOUND_SUGGESTIONS = 8;
const TRANSLATE_URL = "https://translate.googleapis.com/translate_a/single";
// The panel is found among Hammerspoon's own windows by this title.
const PANEL_TITLE = "Dictionary";

const PAGE_PATH = `${__dirname}/define.html`;
const HELPER_PATH = `${__dirname}/helper/define_helper.js`;
// Seconds after the start at which the page is loaded, so the first opening is fast.
const PRELOAD_DELAY = 2;

const DICTIONARY_NAMES_SCRIPT = String.raw`
ObjC.import("CoreServices");
ObjC.bindFunction("DCSCopyAvailableDictionaries", ["id", []]);
ObjC.bindFunction("DCSDictionaryGetName", ["id", ["id"]]);
(function () {
	var names = [];
	var all = $.DCSCopyAvailableDictionaries().allObjects;
	for (var i = 0; i < all.count; i++) {
		names.push($.DCSDictionaryGetName(all.objectAtIndex(i)).js);
	}
	return JSON.stringify(names.sort());
})()`;

const log = logger("define");

function readPage(): string {
	const html = hs.fs.read(PAGE_PATH);
	if (html === null) {
		throw new Error(`define page missing: ${PAGE_PATH}`);
	}
	return html;
}

// The program that answers the spell check and dictionary requests, so
// Hammerspoon does not stand still while they run.
class Helper {
	private task: HSTask | null = null;
	private unread = "";

	constructor(private onAnswer: AnswerHandler) {}

	start(): void {
		if (this.task?.isRunning) {
			return;
		}
		this.unread = "";
		const task = hs.task.create("/usr/bin/osascript", ["-l", "JavaScript", HELPER_PATH], null, null, (stream, data) => {
			// A stopped helper can still send what it had written.
			if (task !== this.task) {
				return;
			}
			if (stream === "stderr") {
				log.w(`helper: ${data}`);
				return;
			}
			this.read(data);
		});
		this.task = task;
		task.start();
	}

	stop(): void {
		this.task?.terminate();
		this.task = null;
	}

	ask(request: HelperRequest): void {
		this.start();
		this.task?.sendInput(`${hs.hashing.base64Encode(JSON.stringify(request))}\n`);
	}

	// Takes the next part of the output. An answer is one line.
	read(output: string): void {
		const lines = (this.unread + output).split("\n");
		this.unread = lines.pop() ?? "";
		for (const line of lines) {
			const answer = /^(\d+) ([a-zA-Z]+) (.*)$/.exec(line);
			if (answer) {
				this.onAnswer(Number(answer[1]), answer[2], answer[3]);
			}
		}
	}
}

// Calls done with the Google Translate reply, or null when the request fails.
function fetchTranslation(query: DefineQuery, done: (reply: TranslateReply | null) => void): void {
	const url =
		TRANSLATE_URL +
		"?client=gtx&dt=t&dt=bd&dj=1&sl=" +
		hs.http.encodeForQuery(query.source) +
		"&tl=" +
		hs.http.encodeForQuery(query.target) +
		"&q=" +
		hs.http.encodeForQuery(query.text);
	hs.http.get(url).then((response) => {
		let reply: TranslateReply | null = null;
		if (response.status === 200) {
			try {
				reply = JSON.parse(response.body) || null;
			} catch {
				reply = null;
			}
		}
		if (!reply) {
			log.w(`translating ${query.text} to ${query.target} failed with status ${response.status}`);
		}
		done(reply);
	});
}

// Calls done with the source language under "source" and the translation
// under "text", or a message under "error" when the request fails.
function fetchGoogle(query: DefineQuery, done: (result: Translated) => void): void {
	fetchTranslation(query, (reply) => {
		if (!reply) {
			done({ error: "Google Translate did not answer." });
			return;
		}
		const parts = (reply.sentences ?? []).map((sentence) => sentence.trans ?? "");
		done({ source: reply.src, text: parts.join("") });
	});
}

export class Define {
	english: DefineLanguage = {
		code: "en",
		name: "English",
		dictionary: "New Oxford American Dictionary",
		thesaurus: "Oxford American Writer.s Thesaurus",
		layout: "oxford",
	};

	languages: DefineLanguage[] = [this.english];
	actions: DefineAction[] = [];

	// Language code a word is translated into when it is already in the tab's language.
	translateBack = "en";

	webview: UIWebView | null = null;
	window: HSUIWindow | null = null;
	visible = false;
	speaker: HSSpeaker | null = null;
	lookupSeq = 0;
	// The newest lookup the helper was asked for.
	looking = { word: "", source: "auto" };
	helper = new Helper((id, fn, argumentJson) => this.onAnswer(id, fn, argumentJson));
	previousWindow: HSWindow | null = null;

	// Tabs follow the order languages are added in.
	addLanguage(language: DefineLanguage): this {
		this.languages.push(language);
		return this;
	}

	addAction(action: DefineAction): this {
		this.actions.push(action);
		return this;
	}

	// Lists the names that a language's dictionary and thesaurus are matched
	// against. Turn on more dictionaries in the Dictionary.app settings.
	dictionaryNames(): string[] {
		const reply = hs.osascript.javascriptSync(DICTIONARY_NAMES_SCRIPT);
		if (!reply?.success || typeof reply.result !== "string") {
			log.w(`dictionary names failed: ${reply?.raw}`);
			return [];
		}
		return JSON.parse(reply.result);
	}

	callPage(fn: string, argumentJson: string): void {
		if (!this.webview) {
			return;
		}
		const script = `window.defineApp && defineApp.${fn}(${argumentJson})`;
		this.webview.evalJSResult(script, (_result, error) => {
			if (error) {
				log.w(`page call ${fn} failed: ${error}`);
			}
		});
	}

	sendToPage(fn: string, payload: unknown): void {
		this.callPage(fn, JSON.stringify(payload));
	}

	// Adds what every request to the helper carries.
	request(question: HelperQuestion): HelperRequest {
		return {
			...question,
			codes: this.languages.map((language) => language.code),
			languages: this.languages,
			maxGuesses: MAX_GUESSES,
			maxCompletions: MAX_COMPLETIONS,
			maxSuggestions: MAX_NOT_FOUND_SUGGESTIONS,
		};
	}

	// seq is the lookupSeq this belongs to. Nothing is sent once a newer lookup starts.
	// source is the language code the word is written in, or "auto".
	translate(word: string, source: string, language: DefineLanguage, seq: number): void {
		const back = this.translateBack;
		const send = (reply: TranslateReply | null, target: string) => {
			if (seq !== this.lookupSeq) {
				return;
			}
			this.sendToPage("onTranslation", {
				word,
				code: language.code,
				target,
				failed: reply === null,
				translation: reply,
			});
		};
		const translateBack = () => {
			fetchTranslation({ text: word, source, target: back }, (reply) => send(reply, back));
		};
		if (source === language.code && back !== language.code) {
			translateBack();
			return;
		}
		fetchTranslation({ text: word, source, target: language.code }, (reply) => {
			if (reply && reply.src === language.code && back !== language.code) {
				translateBack();
				return;
			}
			send(reply, language.code);
		});
	}

	// The page gets onResult first, then onTranslation for each language with
	// translate on. source is the language code the word is written in, or "auto".
	lookup(word: string, source: string): void {
		this.lookupSeq += 1;
		this.looking = { word, source };
		this.helper.ask(this.request({ id: this.lookupSeq, type: "lookup", word }));
	}

	onAnswer(id: number, fn: string, argumentJson: string): void {
		if (fn === "onSuggest") {
			this.callPage(fn, argumentJson);
			return;
		}
		if (fn === "error") {
			log.w(`helper could not answer: ${argumentJson}`);
			return;
		}
		if (fn !== "onResult" || id !== this.lookupSeq) {
			return;
		}
		// The page drops a translation that comes before the result.
		this.callPage(fn, argumentJson);
		for (const language of this.languages) {
			if (language.translate) {
				this.translate(this.looking.word, this.looking.source, language, id);
			}
		}
	}

	// Each result goes to the page as onTranslated, tagged with seq. source is
	// the language code the text is written in, or "auto". The source language
	// itself is skipped.
	translateAll(text: string, source: string, seq?: number): void {
		if (text === "") {
			return;
		}
		for (const language of this.languages) {
			if (language.code === source) {
				continue;
			}
			fetchGoogle({ text, source, target: language.code }, (result) => {
				this.sendToPage("onTranslated", { ...result, seq, target: language.code });
			});
		}
	}

	targetLanguages(): { code: string; name: string }[] {
		return this.languages.map((language) => ({ code: language.code, name: language.name }));
	}

	pageOptions(): { actions: string[]; languages: { code: string; name: string }[] } {
		return { actions: this.actionLabels(), languages: this.targetLanguages() };
	}

	// index counts from 1, as the page numbers its action buttons.
	runAction(index: number, word: string): void {
		const action = this.actions[index - 1];
		if (!action || word === "") {
			return;
		}
		const done = (ok: boolean, message?: string) => {
			this.sendToPage("onActionDone", { index, ok: ok === true, message });
		};
		try {
			action.fn(word, done);
		} catch (err) {
			log.e(`action ${action.label} failed: ${err}`);
			done(false, "Failed");
		}
	}

	actionLabels(): string[] {
		return this.actions.map((action) => action.label);
	}

	suggest(text: string, seq?: number): void {
		// The page can still ask for text that was typed while the panel closed.
		if (!this.visible) {
			return;
		}
		this.helper.ask(this.request({ id: 0, type: "suggest", text, seq }));
	}

	speak(word: string): void {
		if (!this.speaker) {
			this.speaker = hs.speech.create();
		}
		if (this.speaker.isSpeaking) {
			this.speaker.stop();
		}
		this.speaker.speak(word);
	}

	onMessage(body: unknown): void {
		if (typeof body !== "object" || body === null) {
			return;
		}
		const message = body as PageMessage;
		switch (message.type) {
			case "suggest":
				this.suggest(String(message.text ?? ""), message.seq);
				break;
			case "ready":
				// The page loads after the first show sent onShow, so it missed it.
				this.sendToPage("onShow", this.pageOptions());
				break;
			case "lookup":
				this.lookup(String(message.word ?? ""), String(message.source ?? "auto"));
				break;
			case "translate":
				this.translateAll(String(message.text ?? ""), String(message.source ?? "auto"), message.seq);
				break;
			case "action":
				this.runAction(Number(message.index) || 0, String(message.word ?? ""));
				break;
			case "speak":
				this.speak(String(message.word ?? ""));
				break;
			case "close":
				this.hide();
				break;
			case "open":
				if (typeof message.url === "string") {
					hs.urlevent.openURL(message.url);
				}
				break;
		}
	}

	createPanel(): HSUIWindow {
		const webview = hs.ui
			.webview()
			.contentBackground(false)
			.onMessage(MESSAGE_PORT, (body) => this.onMessage(body));
		const window = hs.ui
			.window({ x: 0, y: 0, w: PANEL_SIZE.w, h: PANEL_SIZE.h })
			.titled(false)
			.allowKeyboardFocus(true)
			.acceptFirstClick(true)
			.windowTitle(PANEL_TITLE)
			.backgroundColor("clear")
			.level("normal")
			.behaviorList(["moveToActiveSpace", "transient"])
			.onShow(() => {
				this.visible = true;
			})
			.onHide(() => {
				this.visible = false;
			})
			.webview(webview);
		this.webview = webview;
		this.window = window;
		webview.loadHTML(readPage());
		return window;
	}

	// The panel as hs.window sees it, or null while it is hidden.
	hswindow(): HSWindow | null {
		return hs.application.fromPID(hs.appinfo.pid)?.getWindow(PANEL_TITLE) ?? null;
	}

	show(): void {
		const window = this.window ?? this.createPanel();
		this.previousWindow = hs.window.focusedWindow();
		const screen = hs.screen.main()?.frame;
		if (!screen) {
			return;
		}
		const width = Math.min(PANEL_SIZE.w, screen.w - SCREEN_MARGIN);
		const height = Math.min(PANEL_SIZE.h, screen.h - SCREEN_MARGIN);
		window.setFrame({
			x: screen.x + screen.w / 2 - width / 2,
			y: screen.y + screen.h * 0.45 - height / 2,
			w: width,
			h: height,
		});
		window.show();
		// Typing reaches the panel only once Hammerspoon is the active app.
		const panel = this.hswindow();
		if (!panel) {
			log.w("the panel is not among Hammerspoon's windows, so it was not focused");
		}
		panel?.focus();
		this.sendToPage("onShow", this.pageOptions());
		// The first request to a new helper is slow, so it gets one before a word is typed.
		this.helper.ask(this.request({ id: 0, type: "warm" }));
	}

	// Also brings back the window that was active before the panel opened.
	hide(): void {
		if (!this.window) {
			return;
		}
		this.window.hide();
		this.helper.stop();
		this.previousWindow?.focus();
		this.previousWindow = null;
	}

	isFocused(): boolean {
		const panel = this.hswindow();
		const focused = hs.window.focusedWindow();
		return panel !== null && focused !== null && panel.id === focused.id;
	}

	// Hides the panel only when it is focused, otherwise brings it to the front.
	toggle(): void {
		if (this.visible && this.isFocused()) {
			this.hide();
			return;
		}
		this.show();
	}
}

export const define = new Define();

hs.timer.doAfter(PRELOAD_DELAY, () => {
	if (!define.window) {
		define.createPanel();
	}
});

onShutdown(() => {
	define.helper.stop();
	define.window?.destroy();
});
