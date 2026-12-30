declare const sampleRate: number;
declare function registerProcessor(name: string, processor: unknown): void;
declare class AudioWorkletProcessor {
	readonly port: MessagePort;
}

const MODEL_RATE = 16000;
const PIECE = MODEL_RATE / 10;

/** Sends the sound of the microphone in pieces of 100 ms at 16 kHz. */
class Microphone extends AudioWorkletProcessor {
	private readonly step = sampleRate / MODEL_RATE;
	private position = 0;
	private lastRaw = 0;
	private lastSmooth = 0;
	private piece: number[] = [];

	process(inputs: Float32Array[][]): boolean {
		const input = inputs[0]?.[0];
		if (!input) {
			return true;
		}
		const smooth = this.smooth(input);
		let position = this.position;
		while (position < input.length - 1) {
			const index = Math.floor(position);
			const before = index < 0 ? this.lastSmooth : smooth[index]!;
			const after = smooth[index + 1]!;
			this.piece.push(before + (after - before) * (position - index));
			position += this.step;
		}
		this.position = position - input.length;
		this.lastRaw = input[input.length - 1]!;
		this.lastSmooth = smooth[input.length - 1]!;
		if (this.piece.length >= PIECE) {
			const samples = Float32Array.from(this.piece);
			this.piece = [];
			this.port.postMessage(samples, [samples.buffer]);
		}
		return true;
	}

	// Skipping samples without this turns high tones into noise.
	private smooth(input: Float32Array): Float32Array {
		if (this.step < 2) {
			return input;
		}
		return input.map((sample, i) => {
			const before = i > 0 ? input[i - 1]! : this.lastRaw;
			const after = input[i + 1] ?? sample;
			return (before + sample + after) / 3;
		});
	}
}

registerProcessor('microphone', Microphone);
