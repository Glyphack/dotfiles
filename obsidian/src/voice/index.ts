import { App, Editor, Notice, Platform, Plugin, setIcon } from 'obsidian';
import { LANGUAGES, Language, ModelFiles } from './models';
import microphoneCode from './microphone.worklet.ts?inline';
import transcriberCode from './transcriber.worker.ts?inline';
import type { Answer, Request } from './transcriber.worker';

export const AUTO_DETECT = 'auto';

/** Types what you say into the note. The sound never leaves the device. */
export class VoiceTyping {
	readonly files = new ModelFiles();
	private recording: Recording | null = null;

	constructor(
		private readonly plugin: Plugin,
		private readonly language: () => string,
	) {}

	start(): void {
		const { workspace } = this.plugin.app;
		this.plugin.addCommand({
			id: 'voice-typing',
			name: 'Voice typing',
			icon: 'mic',
			checkCallback: (checking) => {
				if (!this.recording && !workspace.activeEditor?.editor) {
					return false;
				}
				if (!checking) {
					this.toggle();
				}
				return true;
			},
		});
		// The phone turns the microphone off when another app is opened.
		this.plugin.registerDomEvent(document, 'visibilitychange', () => {
			if (document.hidden && Platform.isMobile) {
				this.recording?.finish();
			}
		});
		this.plugin.register(() => this.recording?.close());
	}

	private toggle(): void {
		if (this.recording) {
			this.recording.finish();
			return;
		}
		const recording = new Recording(this.plugin.app, () => (this.recording = null));
		this.recording = recording;
		this.record(recording).catch((error) => recording.fail(error));
	}

	private async record(recording: Recording): Promise<void> {
		const chosen = this.language();
		const languages = (await this.files.downloaded()).filter(
			({ code }) => chosen === AUTO_DETECT || code === chosen,
		);
		if (languages.length === 0) {
			const name = LANGUAGES.find(({ code }) => code === chosen)?.name ?? 'a language';
			throw new Error(`Download ${name} in Dots settings first.`);
		}
		await recording.start(languages);
	}
}

class Recording {
	private readonly bar = document.body.createDiv('dots-voice-bar');
	private readonly textEl = this.bar.createDiv({
		cls: 'dots-voice-text',
		text: 'Starting…',
		attr: { dir: 'auto' },
	});
	private readonly worker = startWorker();
	private stream: MediaStream | null = null;
	private audio: AudioContext | null = null;
	private screenLock: WakeLockSentinel | null = null;
	private text: string | null = null;
	private isFinishing = false;
	private isClosed = false;

	constructor(
		private readonly app: App,
		private readonly onClose: () => void,
	) {
		this.addButton('Cancel', 'x', () => this.close());
		this.addButton('Done', 'check', () => this.finish()).addClass('mod-cta');
		// A press would close the keyboard.
		this.bar.addEventListener('mousedown', (event) => event.preventDefault());
		this.worker.addEventListener('message', ({ data }: MessageEvent<Answer>) => this.read(data));
		this.worker.addEventListener('error', ({ message }) => this.fail(new Error(message)));
	}

	async start(languages: Language[]): Promise<void> {
		this.ask({ type: 'start', languages: languages.map(({ code }) => code) });
		const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
		this.stream = stream;
		if (this.isClosed) {
			this.stopListening();
			return;
		}
		const audio = new AudioContext();
		this.audio = audio;
		const code = URL.createObjectURL(new Blob([microphoneCode], { type: 'text/javascript' }));
		await audio.audioWorklet.addModule(code);
		URL.revokeObjectURL(code);
		if (this.isClosed) {
			return;
		}
		const microphone = new AudioWorkletNode(audio, 'microphone');
		microphone.port.onmessage = ({ data }: MessageEvent<Float32Array<ArrayBuffer>>) => {
			this.ask({ type: 'sound', samples: data }, [data.buffer]);
		};
		audio.createMediaStreamSource(stream).connect(microphone);
		await audio.resume();
		stream.getAudioTracks()[0]?.addEventListener('ended', () => this.finish());
		this.textEl.setText('Listening…');
		await this.keepScreenOn();
	}

	finish(): void {
		if (this.text !== null) {
			this.insert(this.text);
			return;
		}
		if (!this.audio) {
			this.close();
			return;
		}
		if (this.isFinishing) {
			return;
		}
		this.isFinishing = true;
		this.stopListening();
		this.bar.addClass('is-finishing');
		this.ask({ type: 'finish' });
	}

	fail(error: unknown): void {
		if (this.isClosed) {
			return;
		}
		console.error('Voice typing', error);
		new Notice(`Voice typing: ${error instanceof Error ? error.message : String(error)}`);
		this.close();
	}

	close(): void {
		this.isClosed = true;
		this.stopListening();
		this.worker.terminate();
		this.bar.remove();
		this.onClose();
	}

	private read(answer: Answer): void {
		if (this.isClosed) {
			return;
		}
		if (answer.type === 'failed') {
			this.fail(new Error(answer.message));
			return;
		}
		this.textEl.setText(answer.text);
		this.textEl.scrollTop = this.textEl.scrollHeight;
		if (answer.type === 'finished') {
			this.text = answer.text;
			this.bar.removeClass('is-finishing');
			this.insert(answer.text);
		}
	}

	// The text stays in the bar until there is a note to put it in.
	private insert(text: string): void {
		const editor = this.app.workspace.activeEditor?.editor;
		if (!text) {
			new Notice('No speech was heard.');
			this.close();
			return;
		}
		if (!editor) {
			new Notice('Open a note and press done to put the text in it.');
			return;
		}
		insertText(editor, text);
		this.close();
	}

	private stopListening(): void {
		this.stream?.getTracks().forEach((track) => track.stop());
		if (this.audio && this.audio.state !== 'closed') {
			void this.audio.close();
		}
		void this.screenLock?.release();
	}

	// A recording ends when the phone locks itself.
	private async keepScreenOn(): Promise<void> {
		const lock = await navigator.wakeLock.request('screen').catch(() => null);
		this.screenLock = lock;
		if (this.isClosed) {
			void lock?.release();
		}
	}

	private ask(request: Request, transfer: Transferable[] = []): void {
		this.worker.postMessage(request, transfer);
	}

	private addButton(name: string, icon: string, run: () => void): HTMLElement {
		const button = this.bar.createEl('button', { attr: { type: 'button', 'aria-label': name } });
		setIcon(button, icon);
		button.addEventListener('click', run);
		return button;
	}
}

function startWorker(): Worker {
	const code = URL.createObjectURL(new Blob([transcriberCode], { type: 'text/javascript' }));
	const worker = new Worker(code);
	// Safari still reads the code after the worker is made.
	worker.addEventListener('message', () => URL.revokeObjectURL(code), { once: true });
	return worker;
}

function insertText(editor: Editor, text: string): void {
	const start = editor.getCursor('from');
	const before = editor.getLine(start.line).slice(0, start.ch);
	editor.replaceSelection(/\S$/.test(before) ? ` ${text}` : text);
}
