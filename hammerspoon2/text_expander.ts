import { logger } from "./Spoons/Clay/log";

const log = logger("text expander");

// Two colons are a cast in SQL, such as created_at::date, and stay as they are.
const SHORTCUT = /(?<!:):(date|g2mail)$/;
const REMEMBERED_CHARACTERS = 16;
const DELETE_KEY = 51;

// Replaces :date with today's date and :g2mail with the email saved in the keychain.
export function startTextExpander(): void {
	let email: string | null = null;
	// To add a text, use this:
	// echo 'hs.keychain.set("text-expander", "g2mail", "YOUR_EMAIL", { synchronizable: true }); hs.timer.doAfter(0.5, () => hs.reload())' | hs2 --no-prompt
	hs.keychain.get("text-expander", "g2mail").then(
		(saved) => {
			email = saved;
			if (!saved) {
				log.w("no email in the keychain, :g2mail stays off");
			}
		},
		(error) => log.w(`reading the email from the keychain failed: ${error}`),
	);

	let typed = "";
	const { keyDown, leftMouseDown } = hs.eventtap.eventTypes;
	const onEvent = (event: HSEventTapEvent): undefined => {
		if (event.code !== keyDown || event.flags.includes("cmd") || event.flags.includes("ctrl")) {
			typed = "";
			return;
		}
		if (event.keyCode === DELETE_KEY) {
			typed = typed.slice(0, -1);
			return;
		}
		typed = (typed + (event.characters ?? "")).slice(-REMEMBERED_CHARACTERS);

		const match = typed.match(SHORTCUT);
		if (!match) {
			return;
		}
		typed = "";

		const now = new Date();
		const day = `${now.getDate()}`.padStart(2, "0");
		const month = `${now.getMonth() + 1}`.padStart(2, "0");
		const text = match[1] === "date" ? `${day}-${month}-${now.getFullYear()}` : email;
		if (!text) {
			return;
		}
		for (const _ of match[0]) {
			hs.eventtap.makeKeyEventWithCode(DELETE_KEY, true, [])?.post();
			hs.eventtap.makeKeyEventWithCode(DELETE_KEY, false, [])?.post();
		}
		hs.eventtap.keyStrokesAsync(text);
	};

	// Listen-only: macOS hands keys to the app without waiting for this code.
	hs.eventtap.addWatcher([keyDown, leftMouseDown], onEvent, true)?.start();
}
