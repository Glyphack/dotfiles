// Calls fn once, seconds after the last start().
export class DelayedTimer {
	private timer: HSTimer | null = null;

	constructor(
		private seconds: number,
		private fn: () => void,
	) {}

	start(): this {
		this.stop();
		this.timer = hs.timer.doAfter(this.seconds, () => {
			this.timer = null;
			this.fn();
		});
		return this;
	}

	stop(): this {
		this.timer?.stop();
		this.timer = null;
		return this;
	}

	running(): boolean {
		return this.timer !== null;
	}
}
