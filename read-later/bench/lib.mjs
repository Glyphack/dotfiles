// Starts the real Obsidian with a scratch vault and drives it over the DevTools port.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const BENCH = import.meta.dirname;
const PLUGIN = process.env.DOTS ?? path.resolve(BENCH, '../../obsidian');
/** Another number runs a second one next to the first, with its own vault, screen and port. */
export const SLOT = Number(process.env.SLOT ?? 0);
const PORT = 9333 + SLOT * 10;
const DISPLAY = `:${98 + SLOT * 10}`;
const own = (folder) => path.join(BENCH, SLOT ? `${folder}-${SLOT}` : folder);
const VAULT_ID = '0000000000000be4';
export const VAULT = own('vault');
const DATA = own('data');
const SHOTS = own('shots');

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

export function write(file, text) {
	const to = path.join(VAULT, file);
	fs.mkdirSync(path.dirname(to), { recursive: true });
	fs.writeFileSync(to, text);
}
export const read = (file) => fs.readFileSync(path.join(VAULT, file), 'utf8');
export const exists = (file) => fs.existsSync(path.join(VAULT, file));
export const list = (folder) =>
	exists(folder) ? fs.readdirSync(path.join(VAULT, folder)).sort() : [];

/** An empty vault with the built plugin in it. */
export function freshVault() {
	fs.rmSync(VAULT, { recursive: true, force: true });
	fs.rmSync(DATA, { recursive: true, force: true });
	write('.obsidian/app.json', JSON.stringify({ trashOption: 'local' }));
	write('.obsidian/community-plugins.json', '["dots"]');
	installPlugin();
	fs.mkdirSync(DATA, { recursive: true });
	fs.writeFileSync(
		path.join(DATA, 'obsidian.json'),
		JSON.stringify({ vaults: { [VAULT_ID]: { path: VAULT, ts: Date.now(), open: true } }, updateDisabled: true }),
	);
	fs.writeFileSync(path.join(DATA, `${VAULT_ID}.json`), JSON.stringify({ x: 0, y: 0, width: 1400, height: 1000 }));
}

export function installPlugin() {
	const to = path.join(VAULT, '.obsidian/plugins/dots');
	fs.mkdirSync(to, { recursive: true });
	for (const file of ['main.js', 'manifest.json', 'styles.css']) {
		fs.copyFileSync(path.join(PLUGIN, file), path.join(to, file));
	}
}

/** In its data is also the socket where it listens for addresses, or a second one next to it would answer. */
function launch(...args) {
	const app = fs.readdirSync(path.join(BENCH, 'app')).find((name) => name.startsWith('obsidian-'));
	return spawn(
		path.join(BENCH, 'app', app, 'obsidian'),
		['--no-sandbox', '--disable-gpu', `--user-data-dir=${DATA}`, ...args],
		{ env: { ...process.env, DISPLAY, XDG_RUNTIME_DIR: DATA }, stdio: 'ignore' },
	);
}

/** Like opening an obsidian:// address on the Mac: a second start hands it to the running app. */
export async function openUrl(url) {
	await new Promise((resolve) => launch(url).on('exit', resolve));
}

export class Obsidian {
	static async start() {
		const obsidian = new Obsidian();
		obsidian.xvfb = spawn('Xvfb', [DISPLAY, '-screen', '0', '1400x1000x24', '-nolisten', 'tcp'], { stdio: 'ignore' });
		await sleep(500);
		// Killed a moment ago, it does not always start the first time.
		for (let i = 0; !obsidian.socket; i++) {
			if (i === 2) throw new Error('Obsidian does not start.');
			obsidian.process?.kill('SIGKILL');
			obsidian.process = launch(`--remote-debugging-port=${PORT}`);
			await obsidian.connect();
		}
		await obsidian.eval(`(async () => {
			await app.plugins.setEnable(true);
			await new Promise((done) => app.workspace.onLayoutReady(done));
		})()`);
		await obsidian.until(`!!app.plugins.plugins.dots`);
		// The vault is ours, so its plugin can be trusted.
		await sleep(1000);
		await obsidian.eval(`[...document.querySelectorAll('.modal button')].find((el) => el.textContent.startsWith('Trust author'))?.click()`);
		await sleep(1000);
		await obsidian.eval(`document.querySelectorAll('.modal-close-button').forEach((el) => el.click())`);
		// It opens the settings, in a window of their own.
		await obsidian.eval('app.setting.close()');
		await sleep(500);
		return obsidian;
	}

	async connect() {
		for (let i = 0; i < 60; i++) {
			await sleep(500);
			try {
				const pages = await (await fetch(`http://127.0.0.1:${PORT}/json`)).json();
				const page = pages.find(({ url, type }) => type === 'page' && url.startsWith('app://obsidian.md'));
				if (!page) continue;
				this.socket = new WebSocket(page.webSocketDebuggerUrl);
				await new Promise((resolve, reject) => {
					this.socket.onopen = resolve;
					this.socket.onerror = reject;
				});
				break;
			} catch {
				// Not started yet.
			}
		}
		if (!this.socket) return;
		this.waiting = new Map();
		this.errors = [];
		this.nextId = 1;
		this.socket.onmessage = ({ data }) => {
			const message = JSON.parse(data);
			if (message.id) {
				this.waiting.get(message.id)?.(message);
				this.waiting.delete(message.id);
			} else if (message.method === 'Runtime.exceptionThrown') {
				this.errors.push(message.params.exceptionDetails.exception?.description ?? 'error');
			} else if (message.method === 'Runtime.consoleAPICalled' && message.params.type === 'error') {
				this.errors.push(message.params.args.map((arg) => arg.value ?? arg.description).join(' '));
			}
		};
		await this.send('Runtime.enable');
		await this.until(`typeof app !== 'undefined' && !!app.workspace?.layoutReady`);
	}

	send(method, params = {}) {
		const id = this.nextId++;
		this.socket.send(JSON.stringify({ id, method, params }));
		return new Promise((resolve, reject) =>
			this.waiting.set(id, ({ result, error }) => (error ? reject(new Error(error.message)) : resolve(result))),
		);
	}

	async eval(expression) {
		const { result, exceptionDetails } = await this.send('Runtime.evaluate', {
			expression,
			awaitPromise: true,
			returnByValue: true,
			userGesture: true,
		});
		if (exceptionDetails) {
			throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
		}
		return result.value;
	}

	async until(expression, ms = 15000) {
		for (const end = Date.now() + ms; Date.now() < end; await sleep(100)) {
			if (await this.eval(expression).catch(() => false)) return true;
		}
		return false;
	}

	open(file, options = '{}') {
		return this.eval(`app.workspace.getLeaf().openFile(app.vault.getFileByPath(${JSON.stringify(file)}), ${options})`);
	}

	command(id) {
		return this.eval(`app.commands.executeCommandById('dots:${id}')`);
	}

	/** A real press at a point, with the mouse or a finger. */
	async press({ x, y }, touch = false) {
		if (touch) {
			await this.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y }] });
			await this.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
			return;
		}
		for (const type of ['mousePressed', 'mouseReleased']) {
			await this.send('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1 });
		}
	}

	async pressOn(selector, touch = false) {
		const at = await this.eval(`(() => {
			const el = [...document.querySelectorAll(${JSON.stringify(selector)})].find((el) => el.offsetParent || getComputedStyle(el).position === 'fixed' || el.getClientRects().length);
			if (!el) return null;
			const box = el.getBoundingClientRect();
			return { x: box.x + box.width / 2, y: box.y + box.height / 2 };
		})()`);
		if (!at) throw new Error(`Nothing to press: ${selector}`);
		await this.press(at, touch);
	}

	/** Selects from the first text to the end of the last one, in the article on screen. */
	select(from, to = from, nth = 0) {
		return this.eval(`(() => {
			const root = app.workspace.activeLeaf.view.previewMode.containerEl;
			const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
			const find = (text, skip) => {
				while (walker.nextNode()) {
					let at = -1;
					while ((at = walker.currentNode.data.indexOf(text, at + 1)) !== -1) {
						if (skip-- === 0) return [walker.currentNode, at];
					}
				}
				throw new Error('Not on screen: ' + text);
			};
			const range = document.createRange();
			const start = find(${JSON.stringify(from)}, ${nth});
			range.setStart(...start);
			start[0].parentElement.scrollIntoView({ block: 'center' });
			if (${JSON.stringify(from)} === ${JSON.stringify(to)}) {
				range.setEnd(start[0], start[1] + ${to.length});
			} else {
				walker.currentNode = start[0];
				walker.previousNode();
				const [node, at] = find(${JSON.stringify(to)}, 0);
				range.setEnd(node, at + ${to.length});
			}
			getSelection().removeAllRanges();
			getSelection().addRange(range);
		})()`);
	}

	async shot(name) {
		const { data } = await this.send('Page.captureScreenshot', { format: 'png' });
		fs.mkdirSync(SHOTS, { recursive: true });
		fs.writeFileSync(path.join(SHOTS, `${name}.png`), Buffer.from(data, 'base64'));
	}

	async phone(on) {
		await this.eval(`setTimeout(() => app.emulateMobile(${on}), 0)`);
		this.socket.close();
		await sleep(3000);
		await this.connect();
		await this.send('Emulation.setDeviceMetricsOverride', on
			? { width: 390, height: 844, deviceScaleFactor: 2, mobile: true }
			: { width: 1400, height: 1000, deviceScaleFactor: 1, mobile: false });
		await this.send('Emulation.setTouchEmulationEnabled', { enabled: on });
		await this.until(`!!app.plugins.plugins.dots`);
		await sleep(1000);
	}

	async stop() {
		this.socket?.close();
		this.process?.kill();
		await sleep(1500);
		if (this.process?.exitCode === null) this.process.kill('SIGKILL');
		this.xvfb?.kill();
	}
}
