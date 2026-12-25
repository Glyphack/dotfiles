import { HubApi } from "./api";
import { JsonReader } from "./json";
import { LocalToken } from "./token";
import { Util } from "./util";

// bin and log are Spoon options. Every other entry is passed to kobodraw-hub
// as a flag.
export interface HubOptions {
	bin?: string;
	log?: string;
	[flag: string]: string | number | boolean | undefined;
}

interface HubConfig extends HubOptions {
	bin: string;
	log: string;
}

// The hub's resolved settings, as kobodraw-hub info -json prints them.
export interface HubInfo {
	data: string;
	token_file: string;
	http: string;
	ws: string;
	tcp_port: number;
	reports?: string;
}

type InfoResult = [info: HubInfo, error: null] | [info: null, error: string];

// The running processes whose command line matched: process id to command line.
type Processes = Record<string, string>;

export const Hub = {
	// Returns the state of the overlay connection for the ready block.
	overlayStatus: (): string => "not started",

	// The local token in the hub's data folder. start points it at the folder
	// in the hub's info.
	token: new LocalToken(),

	// Called with the new info when Restart hub finds that it changed, for one
	// after kobodraw-hub config http.
	infoChanged: (_info: HubInfo): void => {},

	info: (): HubInfo | null => info,
	running,
	openReports,
	start,
	stop,
	restart,
	announce,
};

// config holds the options of the hub this Spoon starts, null when run was
// given hub = false; bin is the binary the info comes from either way.
let config: HubConfig | null = null;
let bin: string | null = null;
let info: HubInfo | null = null;
let announceTimer: HSTimer | null = null;

const DEFAULTS = {
	log: `${hs.fs.homeDirectory()}/Library/Logs/kobo-draw/hub.log`,
};

// Unix time in whole seconds.
function now(): number {
	return Math.floor(Date.now() / 1000);
}

// Runs a shell command and waits for it. Resolves with what it printed and
// whether it exited with status 0.
async function execute(command: string): Promise<[output: string, ok: boolean]> {
	try {
		const result = await hs.task.shell(command);
		return [result.stdout, true];
	} catch (error) {
		return [(error as { stdout?: string }).stdout ?? "", false];
	}
}

function shellQuote(value: string | number): string {
	return `'${String(value).replace(/'/g, "'\\''")}'`;
}

function dirname(path: string): string {
	const slash = path.lastIndexOf("/");
	return slash < 0 ? "." : path.slice(0, slash);
}

function portOf(address: string): string | null {
	return /:(\d+)$/.exec(address)?.[1] ?? null;
}

// The hub binary that mise run install puts in ~/.local/bin.
function defaultBinary(): string {
	return `${hs.fs.homeDirectory()}/.local/bin/kobodraw-hub`;
}

// Matches only a process whose command line is the binary path, alone or
// followed by options, so neither the shell running the check nor a
// subcommand like kobodraw-hub pair is counted, or stopped. pgrep and
// pkill read the pattern as an extended regular expression, so the
// characters that mean something there, like the ( ) of "Dropbox
// (Personal)", are escaped.
function processPattern(bin: string): string {
	return `^${bin.replace(/[\][().*+?{}|^$\\]/g, "\\$&")}( -|$)`;
}

async function running(bin?: string): Promise<boolean> {
	const [, ok] = await execute(`pgrep -f ${shellQuote(processPattern(bin ?? defaultBinary()))} >/dev/null`);
	return ok;
}

// Matches a kobodraw-hub from any path, alone or followed by options, as
// processPattern does for one binary.
const ANY_HUB = "(^|/)kobodraw-hub( -|$)";

async function processes(pattern: string): Promise<Processes> {
	const out: Processes = {};
	const [list] = await execute(`pgrep -lf ${shellQuote(pattern)}`);
	for (const [, pid, command] of list.matchAll(/(\d+) ([^\n]*)/g)) out[pid] = command;
	return out;
}

// The hubs from another path than cfg.bin that listen on the ports of cfg,
// like one from an old install location, which keep the hub of cfg from
// starting. Only a kobodraw-hub counts, so no other program on the ports is
// ever stopped.
async function strayHubs(cfg: HubConfig): Promise<Processes> {
	const out: Processes = {};
	if (!info) return out;
	let hubs: Processes | null = null;
	let mine: Processes | null = null;
	for (const port of [portOf(info.http), String(info.tcp_port)]) {
		if (!port) continue;
		const [listening] = await execute(`lsof -nP -t -iTCP:${port} -sTCP:LISTEN`);
		for (const pid of listening.match(/\d+/g) ?? []) {
			hubs = hubs ?? (await processes(ANY_HUB));
			mine = mine ?? (await processes(processPattern(cfg.bin)));
			if (pid in hubs && !(pid in mine)) out[pid] = hubs[pid];
		}
	}
	return out;
}

// Whether a hub that the hub of cfg waits for still runs: one from its
// binary, or one of strays, the process ids of hubs from other paths that
// were told to stop. A hub stops listening before it saves, so its ports
// do not say whether it still runs.
async function stillRunning(cfg: HubConfig, strays: string[]): Promise<boolean> {
	if (await Hub.running(cfg.bin)) return true;
	if (strays.length === 0) return false;
	const hubs = await processes(ANY_HUB);
	return strays.some((pid) => pid in hubs);
}

function optionFlags(cfg: HubConfig): string[] {
	const flags: string[] = [];
	for (const key of Object.keys(cfg).sort()) {
		const value = cfg[key];
		if (key === "bin" || key === "log" || value == null) continue;
		const name = `-${key.replace(/_/g, "-")}`;
		if (typeof value === "boolean") {
			flags.push(value ? name : `${name}=false`);
		} else {
			flags.push(`${name} ${shellQuote(value)}`);
		}
	}
	return flags;
}

function infoCommand(cfg: HubConfig): string {
	return [shellQuote(cfg.bin), "info -json", ...optionFlags(cfg)].join(" ");
}

// The shell command that starts the hub with the options in cfg. nohup and
// the & detach it, so it survives a Hammerspoon quit or config reload.
function startCommand(cfg: HubConfig): string {
	return ["nohup", shellQuote(cfg.bin), ...optionFlags(cfg), `>> ${shellQuote(cfg.log)} 2>&1 </dev/null &`].join(" ");
}

// How long kobodraw-hub info may take, in seconds, before it is stopped.
const INFO_SECONDS = 5;

// The hub's resolved settings from kobodraw-hub info -json, or null and
// what to do about it. A binary that is missing, or too old to know info
// (it would start a hub in the foreground instead), is found by its help
// first and never runs info.
async function readInfo(cfg: HubConfig): Promise<InfoResult> {
	const [help] = await execute(`${shellQuote(cfg.bin)} help info 2>&1`);
	if (!help.includes("info -json")) {
		Util.log(`cannot read hub info: ${cfg.bin} is missing or too old: ${help}`);
		return [null, `${cfg.bin} is missing or too old; run the kobo-draw installer again to update the hub`];
	}
	const command = `/usr/bin/perl -e 'alarm shift; exec @ARGV' ${INFO_SECONDS} ${infoCommand(cfg)} 2>&1`;
	const [body, ok] = await execute(command);
	const answer = ok ? JsonReader.decode(body)[0] : null;
	if (
		Util.isTable(answer) &&
		typeof answer.data === "string" &&
		typeof answer.token_file === "string" &&
		typeof answer.http === "string" &&
		typeof answer.ws === "string" &&
		typeof answer.tcp_port === "number"
	) {
		return [answer as unknown as HubInfo, null];
	}
	Util.log(`cannot read hub info from ${command}: ${body || "no output"}`);
	const first = /[^\n]*\S[^\n]*/.exec(body)?.[0] ?? "no answer";
	return [null, `the hub options are not right: ${first}; see kobodraw-hub help config`];
}

// Reads the info for cfg and points the token at its data folder. Resolves
// with the info, or null and what to do about it.
async function resolve(cfg: HubConfig): Promise<InfoResult> {
	const [resolved, err] = await readInfo(cfg);
	if (!resolved) return [null, err];
	info = resolved;
	Hub.token.setDir(dirname(resolved.token_file));
	return [resolved, null];
}

// Opens the resolved reports folder through the hub command, which prepares
// the folder with the same permissions used when the hub writes reports.
async function openReports(): Promise<[ok: boolean, error?: string]> {
	if (!info || !bin || typeof info.reports !== "string" || info.reports === "") {
		return [false, "the reports folder is not available"];
	}
	const command = [
		shellQuote(bin),
		"reports -open -data",
		shellQuote(info.data),
		"-reports",
		shellQuote(info.reports),
	].join(" ");
	const [output, ok] = await execute(command);
	if (!ok) return [false, output || "could not open reports folder"];
	return [true];
}

// How often a restart looks whether the old hub has exited, in seconds:
// often at first, then once a second once it said in the console that the
// old hub still saves (a hub saves and exports pending notes before it
// exits, which can take a while in a cloud folder). It gives up after
// STOP_GIVE_UP seconds, when the old hub must be stuck.
const STOP_POLL = 0.25;
const STOP_SLOW = 15;
const STOP_GIVE_UP = 600;

// A restart that waits for the old hub is kept in hs.userdefaults under
// this key, with the time it began (at) and the hubs from other paths it
// stopped (strays), so the Spoon reloaded meanwhile still starts the hub
// once the old one has exited.
const RESTART_KEY = "kobodraw.restart";

interface Restart {
	at: number;
	strays?: string[];
}

// Counts the waits for an old hub; a wait ends when a later one begins.
let waits = 0;

// How long the alert that says why the hub did not start stays, in seconds.
const FAILURE_ALERT_SECONDS = 10;

// The hub this Spoon started last, until it answers: its binary, its log
// and the size the log had before, so a hub that exits at once can say
// why (announce).
let launched: { bin: string; log: string; from: number } | null = null;

async function launch(cfg: HubConfig): Promise<void> {
	hs.fs.mkdir(dirname(cfg.log));
	launched = { bin: cfg.bin, log: cfg.log, from: hs.fs.exists(cfg.log) ? (hs.fs.attributes(cfg.log)?.size ?? 0) : 0 };
	await execute(startCommand(cfg));
	Util.log(`hub started, log at ${cfg.log}`);
}

// Why the hub this Spoon started has exited: the last line it wrote to its
// log, without the time. null while it runs, and while it has written
// nothing (it may not have started yet).
async function startFailure(): Promise<string | null> {
	const hub = launched;
	if (!hub || (await Hub.running(hub.bin))) return null;
	if (!hs.fs.exists(hub.log)) return null;
	const text = hs.fs.read(hub.log, hub.from) ?? "";
	const last = text.split("\n").findLast((line) => /\S/.test(line));
	if (last === undefined) return null;
	return last.replace(/^\d+\/\d+\/\d+ \d+:\d+:\d+ /, "");
}

// Starts the hub with cfg once the old one, and the hubs from other paths
// in strays, have exited, then prints the ready block.
function startOnceStopped(cfg: HubConfig, strays: string[]): void {
	waits += 1;
	const wait = waits;
	let waited = 0;
	let told = false;
	hs.userdefaults.set(RESTART_KEY, { at: now(), strays });
	const check = async (): Promise<void> => {
		if (wait !== waits) return;
		const stopping = await stillRunning(cfg, strays);
		if (wait !== waits) return;
		if (!stopping) {
			hs.userdefaults.clear(RESTART_KEY);
			await launch(cfg);
			Hub.announce();
			return;
		}
		if (waited >= STOP_GIVE_UP) {
			hs.userdefaults.clear(RESTART_KEY);
			Util.log(
				`the old hub has not exited after ${STOP_GIVE_UP} seconds; quit kobodraw-hub in Activity Monitor, ` +
					`then pick Restart hub again. See ${cfg.log}`,
			);
			return;
		}
		if (waited >= STOP_SLOW && !told) {
			told = true;
			Util.log(
				`the old hub still saves after ${STOP_SLOW} seconds; the new one starts once it has exited. See ${cfg.log}`,
			);
		}
		const step = told ? 1 : STOP_POLL;
		waited += step;
		hs.timer.doAfter(step, check);
	};
	hs.timer.doAfter(STOP_POLL, check);
}

// Seconds in an elapsed time as ps prints it: [[dd-]hh:]mm:ss.
function elapsedSeconds(text: string): number | null {
	const withDays = /^\s*(\d+)-([\d:]+)/.exec(text);
	const clock = withDays ? withDays[2] : /^\s*([\d:]+)/.exec(text)?.[1];
	if (!clock) return null;
	let total = 0;
	for (const part of clock.match(/\d+/g) ?? []) total = total * 60 + Number(part);
	return Number(withDays?.[1] ?? 0) * 86400 + total;
}

// Whether the running hub started before its binary was last written: an
// update installed while it ran.
async function outdated(bin: string): Promise<boolean> {
	// hs.fs.attributes does not follow a symbolic link, so the path is resolved first.
	const file = hs.fs.pathToAbsolute(bin);
	const modified = file ? hs.fs.attributes(file)?.modificationDate : undefined;
	const [etime] = await execute(`ps -o etime= -p "$(pgrep -o -f ${shellQuote(processPattern(bin))})"`);
	const age = elapsedSeconds(etime);
	return modified !== undefined && age !== null && now() - age < modified - 2;
}

// Reads the hub's info (Hub.info), then starts the hub detached. opts are
// the hub options: bin and log are Spoon options, every other entry is a
// hub flag. opts false leaves the hub process alone: the info then comes
// from the default binary and Restart hub does nothing. A running hub
// older than the binary is restarted, and one that a Restart hub before a
// config reload still waits for is followed by a new one once it has
// exited. A hub from another path that has the ports is restarted the same
// way. Resolves with whether a new hub was started now and, when the info
// cannot be read, what to do about it; the hub is then not started.
async function start(opts?: HubOptions | false): Promise<[started: boolean, error?: string]> {
	const cfg: HubConfig = { bin: defaultBinary(), ...Util.merged<HubOptions>(DEFAULTS, opts || {}) } as HubConfig;
	bin = cfg.bin;
	config = null;
	info = null;
	const [resolved, err] = await resolve(cfg);
	if (!resolved) return [false, err];
	if (opts === false) return [false];
	config = cfg;
	const restarting = hs.userdefaults.get(RESTART_KEY) as Restart | null;
	const strays = restarting?.strays ?? [];
	if (restarting && now() - restarting.at < STOP_GIVE_UP && (await stillRunning(cfg, strays))) {
		Util.log("the hub is still stopping after Restart hub; it starts again once it has exited");
		startOnceStopped(cfg, strays);
		return [false];
	}
	hs.userdefaults.clear(RESTART_KEY);
	if (Object.keys(await strayHubs(cfg)).length > 0) {
		await Hub.restart();
	} else if (!(await Hub.running(cfg.bin))) {
		await launch(cfg);
		return [true];
	} else if (await outdated(cfg.bin)) {
		Util.log(`the running hub is older than ${cfg.bin}; restarting it`);
		await Hub.restart();
	} else {
		Util.log("hub already running");
	}
	return [false];
}

// Stops a hub started from this binary. The hub saves and exports pending
// notes before it exits.
async function stop(bin?: string): Promise<void> {
	await execute(`pkill -f ${shellQuote(processPattern(bin ?? defaultBinary()))}`);
}

// Stops the hub, and a hub from another path that has its ports, then
// starts it again with the options of the last start call once they have
// exited, however long they take to save, and prints the ready block. A
// later restart, or a config reload, takes over the wait. Both are told
// to stop with SIGTERM, which they answer by saving first; none is ever
// killed. A hub the Spoon did not start (run with hub = false) is left
// alone.
async function restart(): Promise<void> {
	const cfg = config;
	if (!cfg) {
		Util.log("Restart hub does nothing: run was given hub = false, so the hub runs some other way");
		return;
	}
	const old = info;
	const [resolved] = await resolve(cfg);
	if (resolved && resolved.ws !== old?.ws) Hub.infoChanged(resolved);
	const strays: string[] = [];
	for (const [pid, command] of Object.entries(await strayHubs(cfg))) {
		Util.log(
			`stopping process ${pid}, a kobodraw-hub from another path than ${cfg.bin} that has the hub's ports: ${command}`,
		);
		await execute(`kill -TERM ${pid}`);
		strays.push(pid);
	}
	await Hub.stop(cfg.bin);
	Util.log("hub stopping, it starts again once it has exited");
	startOnceStopped(cfg, strays);
}

// Prints the hub's ready text and the Spoon's overlay state.
function printReady(statusBody: string | null | undefined): void {
	const status = JsonReader.decode(statusBody ?? "")[0];
	const ready =
		Util.isTable(status) && typeof status.ready === "string"
			? status.ready
			: `kobodraw: the hub answers at ${info?.http}\n`;
	console.log(`${ready}  overlay     ${Hub.overlayStatus()}`);
}

// Asks the hub for its status once a second until it answers, then prints
// where everything is. Each try reads the local token again, since the hub
// writes it on its first start. Gives up after opts.maxTries tries (default
// 30) with the last problem and a hint to the log, at once when the hub
// refuses the token, and at once when the hub this Spoon started has
// exited: then an alert and the console say why, from the hub's log (for
// one, another hub runs with its data folder).
function announce(opts?: { maxTries?: number }): void {
	if (!info) return;
	const httpPort = portOf(info.http);
	const maxTries = opts?.maxTries ?? 30;
	const api = new HubApi(`http://127.0.0.1:${httpPort}`, Hub.token);
	let tries = 0;
	announceTimer?.stop();
	const check = async (): Promise<void> => {
		tries += 1;
		const reason = await startFailure();
		if (!timer.running()) return;
		if (reason) {
			timer.stop();
			Util.log(`the hub did not start: ${reason}; see ${launched?.log}`);
			hs.ui.alert(`kobodraw: the hub did not start: ${reason}`).duration(FAILURE_ALERT_SECONDS).show();
			launched = null;
			return;
		}
		api.get("/api/status", (code, body) => {
			if (!timer.running()) return;
			if (code === 200) {
				timer.stop();
				launched = null;
				printReady(body);
				return;
			}
			if (code === 401) {
				timer.stop();
				Util.log(`the hub refused the local token in ${Hub.token.path()}; is it running with another data folder?`);
				return;
			}
			if (tries < maxTries) return;
			timer.stop();
			launched = null;
			Util.log(
				`hub did not answer on port ${httpPort} after ${tries} seconds (${HubApi.failure(code, body)}); ` +
					`see ${config ? config.log : "the hub log"}`,
			);
		});
	};
	const timer = hs.timer.doEvery(1, check);
	announceTimer = timer;
	check();
}
