import { LANGUAGE_DETECTOR, LANGUAGES, ModelFiles, SPEECH_FINDER, unzip } from './models';
import wasm from './tinyasr.wasm.gz';

export type Request =
	| { type: 'start'; languages: string[] }
	| { type: 'sound'; samples: Float32Array<ArrayBuffer> }
	| { type: 'finish' };

export type Answer =
	| { type: 'text'; text: string }
	| { type: 'finished'; text: string }
	| { type: 'failed'; message: string };

const RATE = 16000;
const ERROR_BYTES = 512;
const NUMBER_BYTES = 4;
// Without silence around the speech the first word can be lost, and the last one
// can end with dots as if you were still speaking.
const SILENCE = new Float32Array(RATE / 2);

const DETECT_EVERY = RATE / 2;
const DETECT_FROM_AT_MOST = 60 * RATE;
const ENOUGH_SPEECH = RATE;
const PLENTY_OF_SPEECH = 4 * RATE;
const SURE = 0.8;

const REFRESH_EVERY = 0.6 * RATE;
// Showing the open sentence takes at most a quarter of the time, so a slow phone keeps up.
const REST = 3;

/** How many guesses are followed at once. */
const Beam = { best: 0, fast: 1 };

/** The functions of tinyasr.h and tinylid.h. Numbers named after things are addresses in `memory`. */
interface TinyAsr {
	memory: WebAssembly.Memory;
	tinyasr_alloc(size: number): number;
	tinyasr_dealloc(address: number, size: number): void;
	tinyasr_load(
		model: number,
		modelSize: number,
		speechFinder: number,
		speechFinderSize: number,
		error: number,
		errorSize: number,
	): number;
	tinyasr_free(model: number): void;
	tinyasr_file_new(
		model: number,
		language: number,
		beam: number,
		error: number,
		errorSize: number,
	): number;
	tinyasr_file_push(file: number, samples: number, count: number): void;
	tinyasr_file_finish(file: number): void;
	tinyasr_file_next(file: number): number;
	/** Where the sentence that is not finished starts, in seconds. */
	tinyasr_file_position(file: number): number;
	tinyasr_file_free(file: number): void;
	tinylid_load(model: number, size: number): number;
	tinylid_set_vad(detector: number, speechFinder: number, size: number): number;
	tinylid_speech(detector: number, samples: number, count: number, speech: number): bigint;
	tinylid_num_languages(detector: number): number;
	tinylid_language(detector: number, index: number): number;
	tinylid_predict(
		detector: number,
		samples: number,
		count: number,
		rate: number,
		exact: number,
		probabilities: number,
	): number;
	tinylid_restrict(
		detector: number,
		probabilities: number,
		languages: number,
		restricted: number,
	): number;
}

interface Word {
	text: string;
	/** True when the word follows the previous one without a space. */
	join?: boolean;
}

interface Detection {
	language: string;
	/** From 0 to 1, compared with only the other languages to choose from. */
	sureness: number;
	/** How many samples have speech. */
	speech: number;
}

class Library {
	private constructor(readonly run: TinyAsr) {}

	static async open(): Promise<Library> {
		const now = () => performance.now() / 1000;
		const { instance } = await WebAssembly.instantiate(
			await unzip(new Blob([wasm]).stream()),
			{ env: { now } },
		);
		return new Library(instance.exports as unknown as TinyAsr);
	}

	/** Lends memory to `use`, filled with the data when there is any. */
	lend<T>(data: Uint8Array | number, use: (address: number, size: number) => T): T {
		const size = typeof data === 'number' ? data : data.length;
		const address = this.run.tinyasr_alloc(size);
		const memory = new Uint8Array(this.run.memory.buffer, address, size);
		if (typeof data === 'number') {
			memory.fill(0);
		} else {
			memory.set(data);
		}
		try {
			return use(address, size);
		} finally {
			this.run.tinyasr_dealloc(address, size);
		}
	}

	lendText<T>(text: string, use: (address: number) => T): T {
		return this.lend(new TextEncoder().encode(`${text}\0`), use);
	}

	lendSamples<T>(samples: Float32Array, use: (address: number, count: number) => T): T {
		const bytes = new Uint8Array(samples.buffer, samples.byteOffset, samples.byteLength);
		return this.lend(bytes, (address) => use(address, samples.length));
	}

	text(address: number): string {
		const memory = new Uint8Array(this.run.memory.buffer);
		return new TextDecoder().decode(memory.slice(address, memory.indexOf(0, address)));
	}

	/** Runs something that returns an address, or 0 with the reason in `error`. */
	make(create: (error: number, size: number) => number): number {
		return this.lend(ERROR_BYTES, (error, size) => {
			const made = create(error, size);
			if (!made) {
				throw new Error(this.text(error));
			}
			return made;
		});
	}
}

class LanguageDetector {
	private readonly codes: string[];

	private constructor(
		private readonly library: Library,
		private readonly detector: number,
		private readonly languages: string[],
	) {
		const { run } = library;
		this.codes = Array.from({ length: run.tinylid_num_languages(detector) }, (_, i) =>
			library.text(run.tinylid_language(detector, i)),
		);
	}

	static async open(library: Library, files: ModelFiles, languages: string[]) {
		const { run } = library;
		const model = await files.read(LANGUAGE_DETECTOR);
		const speechFinder = await files.read(SPEECH_FINDER);
		const detector = library.lend(model, (address, size) => run.tinylid_load(address, size));
		library.lend(speechFinder, (address, size) => run.tinylid_set_vad(detector, address, size));
		return new LanguageDetector(library, detector, languages);
	}

	/** Returns null when there is no speech. */
	detect(samples: Float32Array): Detection | null {
		const { library, detector } = this;
		return library.lend(samples.byteLength, (heard) => {
			const speech = library.lendSamples(samples, (address, count) =>
				Number(library.run.tinylid_speech(detector, address, count, heard)),
			);
			if (speech <= 0) {
				return null;
			}
			const probabilities = this.probabilities(heard, speech);
			const total = probabilities.reduce((sum, probability) => sum + probability, 0);
			const highest = Math.max(...probabilities);
			return {
				language: this.languages[probabilities.indexOf(highest)]!,
				sureness: total > 0 ? highest / total : 0,
				speech,
			};
		});
	}

	/** One for each language to choose from. */
	private probabilities(speech: number, count: number): number[] {
		const { library, detector, codes, languages } = this;
		const { run } = library;
		return library.lend(codes.length * NUMBER_BYTES, (all) =>
			library.lendText(languages.join(','), (candidates) => {
				run.tinylid_predict(detector, speech, count, RATE, 0, all);
				run.tinylid_restrict(detector, all, candidates, all);
				const values = new Float32Array(run.memory.buffer, all, codes.length);
				return languages.map((language) => values[codes.indexOf(language)]!);
			}),
		);
	}
}

/** Turns sound into words, sentence by sentence. */
class Recognition {
	private readonly file: number;

	constructor(
		private readonly library: Library,
		model: number,
		language: string,
		beam: number,
	) {
		this.file = library.make((error, errorSize) =>
			library.lendText(language, (code) =>
				library.run.tinyasr_file_new(model, code, beam, error, errorSize),
			),
		);
	}

	/** The first sample of the sentence that is not finished. */
	get position(): number {
		return Math.round(this.library.run.tinyasr_file_position(this.file) * RATE);
	}

	hear(samples: Float32Array): void {
		this.library.lendSamples(samples, (address, count) =>
			this.library.run.tinyasr_file_push(this.file, address, count),
		);
	}

	/** The words of the sentences that were finished since the last call. */
	words(): Word[] {
		const { run } = this.library;
		const words: Word[] = [];
		for (let next = run.tinyasr_file_next(this.file); next; next = run.tinyasr_file_next(this.file)) {
			words.push(...(JSON.parse(this.library.text(next)) as Word[]));
		}
		return words;
	}

	/** Returns the words that are left. */
	finish(): Word[] {
		this.library.run.tinyasr_file_finish(this.file);
		return this.words();
	}

	close(): void {
		this.library.run.tinyasr_file_free(this.file);
	}
}

/** Turns one recording into text while it is being made. */
class Transcriber {
	private readonly heard = [SILENCE];
	private heardCount = SILENCE.length;
	private detectAt = 0;
	private refreshAt = 0;
	private language = '';
	private model = 0;
	private recognition: Recognition | null = null;
	private finished: Word[] = [];
	/** The sentence that is being spoken. Its words can still change. */
	private open: Word[] = [];

	private constructor(
		private readonly library: Library,
		private readonly files: ModelFiles,
		/** Null when there is only one language to choose from. */
		private readonly detector: LanguageDetector | null,
	) {}

	static async open(languages: string[]): Promise<Transcriber> {
		const library = await Library.open();
		const files = new ModelFiles();
		if (languages.length > 1) {
			const detector = await LanguageDetector.open(library, files, languages);
			return new Transcriber(library, files, detector);
		}
		const transcriber = new Transcriber(library, files, null);
		await transcriber.use(languages[0]!);
		return transcriber;
	}

	get text(): string {
		return [...this.finished, ...this.open].reduce(
			(text, word) => text + (text && !word.join ? ' ' : '') + word.text,
			'',
		);
	}

	async hear(samples: Float32Array<ArrayBuffer>): Promise<void> {
		this.heard.push(samples);
		this.heardCount += samples.length;
		if (!this.recognition) {
			await this.chooseLanguage();
			return;
		}
		this.recognition.hear(samples);
		this.update(this.recognition);
	}

	async finish(): Promise<string> {
		const detection = this.detect();
		if (this.detector && !detection) {
			return '';
		}
		if (detection && detection.language !== this.language) {
			await this.use(detection.language);
		}
		this.recognition!.hear(SILENCE);
		this.finished.push(...this.recognition!.finish());
		this.open = [];
		return this.text;
	}

	private async chooseLanguage(): Promise<void> {
		if (this.heardCount < this.detectAt) {
			return;
		}
		this.detectAt = this.heardCount + DETECT_EVERY;
		const detection = this.detect();
		if (!detection || detection.speech < ENOUGH_SPEECH) {
			return;
		}
		if (detection.sureness >= SURE || detection.speech >= PLENTY_OF_SPEECH) {
			await this.use(detection.language);
			this.update(this.recognition!);
		}
	}

	private detect(): Detection | null {
		return this.detector?.detect(this.sound(0, DETECT_FROM_AT_MOST)) ?? null;
	}

	private sound(from: number, to: number): Float32Array {
		const samples = new Float32Array(Math.max(0, Math.min(to, this.heardCount) - from));
		let start = -from;
		for (const piece of this.heard) {
			if (start >= samples.length) {
				break;
			}
			const wanted = piece.subarray(Math.max(0, -start), samples.length - start);
			samples.set(wanted, Math.max(0, start));
			start += piece.length;
		}
		return samples;
	}

	/** Starts again from the first sound in the given language. */
	private async use(language: string): Promise<void> {
		const { library } = this;
		const { run } = library;
		this.recognition?.close();
		this.recognition = null;
		run.tinyasr_free(this.model);
		this.model = 0;
		this.finished = [];
		this.open = [];

		const { file } = LANGUAGES.find(({ code }) => code === language)!;
		const model = await this.files.read(file);
		const speechFinder = await this.files.read(SPEECH_FINDER);
		this.model = library.make((error, errorSize) =>
			library.lend(model, (address, size) =>
				library.lend(speechFinder, (finder, finderSize) =>
					run.tinyasr_load(address, size, finder, finderSize, error, errorSize),
				),
			),
		);
		this.language = language;
		this.recognition = new Recognition(library, this.model, language, Beam.best);
		this.recognition.hear(this.sound(0, this.heardCount));
	}

	private update(recognition: Recognition): void {
		const words = recognition.words();
		if (words.length > 0) {
			this.finished.push(...words);
			this.refreshAt = 0;
		}
		if (this.heardCount < this.refreshAt) {
			return;
		}
		const started = performance.now();
		const open = new Recognition(this.library, this.model, this.language, Beam.fast);
		open.hear(this.sound(recognition.position, this.heardCount));
		this.open = open.finish();
		open.close();
		const took = ((performance.now() - started) / 1000) * RATE;
		this.refreshAt = this.heardCount + Math.max(REFRESH_EVERY, REST * took);
	}
}

let transcriber: Transcriber;
let shown = '';

async function handle(request: Request): Promise<void> {
	if (request.type === 'start') {
		transcriber = await Transcriber.open(request.languages);
		return;
	}
	if (request.type === 'finish') {
		answer({ type: 'finished', text: await transcriber.finish() });
		return;
	}
	await transcriber.hear(request.samples);
	if (transcriber.text !== shown) {
		shown = transcriber.text;
		answer({ type: 'text', text: shown });
	}
}

function answer(message: Answer): void {
	postMessage(message);
}

let work = Promise.resolve();

addEventListener('message', ({ data }: MessageEvent<Request>) => {
	work = work.then(() => handle(data));
	work.catch((error: unknown) => {
		answer({ type: 'failed', message: error instanceof Error ? error.message : String(error) });
	});
});
