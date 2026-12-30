const MODELS_URL =
	'https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models';
const DATABASE = 'dots-voice';
const STORE = 'files';

/** Finds where speech starts and ends. */
export const SPEECH_FINDER = 'silero_vad.onnx';
/** Tells which language is spoken. */
export const LANGUAGE_DETECTOR = 'tinylid.bin';

export interface Language {
	code: string;
	name: string;
	file: string;
	megabytes: number;
}

export const LANGUAGES: Language[] = [
	{ code: 'en', name: 'English', file: 'en-ru-uk.tzf', megabytes: 33 },
	{ code: 'fa', name: 'Farsi', file: 'fa.tzf', megabytes: 36 },
	{ code: 'nl', name: 'Dutch', file: 'nl-sv-no-da-is-af.tzf', megabytes: 38 },
];

/** The model files on this device. They are not in the vault, so they do not sync. */
export class ModelFiles {
	/** Percent done of each language that is being downloaded. */
	readonly downloads = new Map<Language, number>();
	onChange: () => void = () => undefined;
	private sharedDownload: Promise<void> | null = null;

	async downloaded(): Promise<Language[]> {
		const names = await inStore('readonly', (store) => store.getAllKeys());
		return LANGUAGES.filter(({ file }) => names.includes(file));
	}

	async read(name: string): Promise<Uint8Array<ArrayBuffer>> {
		const bytes = await inStore('readonly', (store) => store.get(name) as IDBRequest<unknown>);
		if (!(bytes instanceof ArrayBuffer)) {
			throw new Error(`${name} is not downloaded.`);
		}
		return new Uint8Array(bytes);
	}

	async remove(language: Language): Promise<void> {
		await inStore('readwrite', (store) => store.delete(language.file));
		this.onChange();
	}

	async download(language: Language): Promise<void> {
		this.setProgress(language, 0);
		try {
			this.sharedDownload ??= downloadShared().finally(() => (this.sharedDownload = null));
			await this.sharedDownload;
			await fetchFile(language.file, (percent) => this.setProgress(language, percent));
		} finally {
			this.downloads.delete(language);
			this.onChange();
		}
	}

	private setProgress(language: Language, percent: number): void {
		if (this.downloads.get(language) !== percent) {
			this.downloads.set(language, percent);
			this.onChange();
		}
	}
}

export function unzip(stream: ReadableStream<Uint8Array<ArrayBuffer>>): Promise<ArrayBuffer> {
	return new Response(stream.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
}

/** The files that every language needs. */
async function downloadShared(): Promise<void> {
	const names = await inStore('readonly', (store) => store.getAllKeys());
	for (const name of [SPEECH_FINDER, LANGUAGE_DETECTOR]) {
		if (!names.includes(name)) {
			await fetchFile(name, () => undefined);
		}
	}
}

async function fetchFile(name: string, onProgress: (percent: number) => void): Promise<void> {
	const response = await fetch(`${MODELS_URL}/${name}.gz`);
	if (!response.ok || !response.body) {
		throw new Error(`The server answered with ${response.status}.`);
	}
	const size = Number(response.headers.get('content-length'));
	let received = 0;
	const counter = new TransformStream<Uint8Array<ArrayBuffer>, Uint8Array<ArrayBuffer>>({
		transform(chunk, controller) {
			received += chunk.length;
			onProgress(Math.floor((received / size) * 100));
			controller.enqueue(chunk);
		},
	});
	const bytes = await unzip(response.body.pipeThrough(counter));
	await inStore('readwrite', (store) => store.put(bytes, name));
}

function inStore<T>(
	mode: IDBTransactionMode,
	run: (store: IDBObjectStore) => IDBRequest<T>,
): Promise<T> {
	return new Promise((resolve, reject) => {
		const opening = indexedDB.open(DATABASE, 1);
		opening.onupgradeneeded = () => opening.result.createObjectStore(STORE);
		opening.onerror = () => reject(opening.error ?? new Error('No storage.'));
		opening.onsuccess = () => {
			const database = opening.result;
			const transaction = database.transaction(STORE, mode);
			const request = run(transaction.objectStore(STORE));
			transaction.oncomplete = () => {
				database.close();
				resolve(request.result);
			};
			transaction.onabort = () => {
				database.close();
				reject(transaction.error ?? new Error('The storage is full.'));
			};
		};
	});
}
