import { logger } from "../../Spoons/Clay/log";
import { Tasks, type Result } from "../../tasks";
import type { Choice } from "../list";

// An argument of a script, as its header describes it.
export interface Argument {
	// "text" or "dropdown", text when missing
	type?: string;
	// name of the field, shown when there is no placeholder
	title?: string;
	// shown in the empty field
	placeholder?: string;
	// true when the script also runs without it
	optional?: boolean;
	// value the field starts with
	default?: string;
	// the choices of a dropdown
	data?: { title: string; value: string }[];
}

export interface ScriptChoice extends Choice {
	// the path of the script, quoted for fish
	command: string;
}

const FISH = "/opt/homebrew/bin/fish";
const LABEL = "Script";
const MAX_ARGUMENTS = 3;
const MESSAGE_SECONDS = 3;
const FAILURE_SECONDS = 6;
// What fish reports for a program that was stopped by the abort signal.
const ABORT_EXIT_CODE = 134;

const log = logger("launcher.scripts");

// Returns the values in the header of a script by key. The header is in
// Raycast's format, with lines such as "# @raycast.title Hue On" or
// "// @raycast.argument1 { ... }".
function readHeader(path: string): Map<string, string> {
	const header = new Map<string, string>();
	hs.fs.eachLine(path, (line) => {
		const found = /^[^A-Za-z0-9]*@raycast\.([A-Za-z0-9]+)\s+(.*?)\s*$/.exec(line);
		if (found && !header.has(found[1])) {
			header.set(found[1], found[2]);
		}
	});
	return header;
}

// Returns the described arguments in order, or null when one cannot be read.
function argumentsOf(header: Map<string, string>, path: string): Argument[] | null {
	const described: Argument[] = [];
	for (let index = 1; index <= MAX_ARGUMENTS; index++) {
		const value = header.get(`argument${index}`);
		if (value === undefined) {
			continue;
		}
		let argument: unknown;
		try {
			argument = JSON.parse(value);
		} catch {
			argument = null;
		}
		if (typeof argument !== "object" || argument === null) {
			log.w(`${path} is not in the list, its argument${index} is not valid JSON`);
			return null;
		}
		described.push(argument as Argument);
	}
	return described;
}

function lastLine(text: string): string | undefined {
	return /([^\r\n]+)\s*$/.exec(text)?.[1];
}

// Returns the last line of text when it has a word in it.
function lastWords(text: string): string | undefined {
	const line = lastLine(text);
	return line !== undefined && /[A-Za-z]/.test(line) ? line : undefined;
}

// macOS stops a program with this signal when it uses something that the app
// it was started from has no permission text for. The program prints no reason.
function wasAborted(result: Result): boolean {
	return result.exitCode === ABORT_EXIT_CODE || result.message.includes("Abort trap");
}

function failureReason(result: Result): string {
	if (wasAborted(result)) {
		return "macOS stopped it, probably because Hammerspoon may not use something it needs, such as Bluetooth";
	}
	return lastWords(result.message) ?? lastWords(result.output) ?? `it ended with code ${result.exitCode}`;
}

function showResult(choice: ScriptChoice, result: Result): void {
	if (!result.ok) {
		log.e(`${choice.text} failed (exit ${result.exitCode}): ${result.message}`);
		hs.ui.alert(`${choice.text} failed: ${failureReason(result)}`).duration(FAILURE_SECONDS).show();
		return;
	}
	const line = lastLine(result.output);
	if (line !== undefined) {
		hs.ui.alert(line).duration(MESSAGE_SECONDS).show();
	}
}

// Encodes every byte of text but those of ASCII letters, digits and - . _ ~ as % and two hex digits.
function percentEncode(text: string): string {
	return encodeURIComponent(text).replace(/[!'()*]/g, (char) => `%${char.charCodeAt(0).toString(16).toUpperCase()}`);
}

// Decodes the arguments of fish into $values. Line breaks at the end of a value
// are dropped.
const DECODE_VALUES = [
	"set -l values",
	"for value in $argv",
	'\tset -a values "$(string unescape --style=url -- $value)"',
	"end",
	"",
].join("\n");

// Returns null when the file has no title in its header, or an argument that
// cannot be read.
function choiceFor(path: string): ScriptChoice | null {
	const header = readHeader(path);
	const title = header.get("title");
	if (title === undefined) {
		return null;
	}
	const described = argumentsOf(header, path);
	if (!described) {
		return null;
	}
	const detail = header.get("description") ?? header.get("packageName");
	return {
		id: `script:${path}`,
		kind: "script",
		label: LABEL,
		text: title,
		detail: detail ?? "",
		matchDetail: detail ?? LABEL,
		emoji: header.get("icon"),
		command: `'${path.replace(/[\\']/g, "\\$&")}'`,
		arguments: described.length > 0 ? described : undefined,
	};
}

// Lists and runs the scripts in a folder that describe themselves in a header.
export class ScriptSource {
	constructor(public folder: string) {}

	// Lists the folder anew each time. The choices are in the order of their titles.
	load(done: (choices: ScriptChoice[]) => void): void {
		const choices: ScriptChoice[] = [];
		for (const name of hs.fs.list(this.folder) ?? []) {
			const path = `${this.folder}/${name}`;
			// A link to a file counts as a file.
			const target = hs.fs.pathToAbsolute(path);
			if (target === null || !hs.fs.isFile(target)) {
				continue;
			}
			const choice = choiceFor(path);
			if (choice) {
				choices.push(choice);
			}
		}
		choices.sort((a, b) => (a.text < b.text ? -1 : a.text > b.text ? 1 : 0));
		done(choices);
	}

	// Runs the script in fish, in its own folder. values holds a value for every
	// argument, in order, with an empty text for each one left out. They are passed
	// next to the command and not in it, so fish never reads them as part of the
	// command. They are encoded because macOS splits letters such as an accented e
	// in the arguments of a program it starts.
	pick(choice: ScriptChoice, values: string[]): void {
		const args = ["-lc", `${DECODE_VALUES}${choice.command} $values`, "--", ...values.map(percentEncode)];
		Tasks.run({ path: FISH, args, directory: this.folder }, (result) => showResult(choice, result));
	}
}
