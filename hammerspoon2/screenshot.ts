const SCREENCAPTURE = "/usr/sbin/screencapture";
const ALERT_SECONDS = 2;

export class Screenshot {
	dir: string;
	last: string | null = null;
	watcher: HSPathWatcher | null = null;

	constructor() {
		this.dir = hs.fs.tempDirectory().replace(/\/$/, "") + "/screenshots";
		hs.fs.mkdir(this.dir);
	}

	region(): void {
		this.capture(["-i"]);
	}

	// Captures the window that is clicked.
	window(): void {
		this.capture(["-i", "-w"]);
	}

	fullScreen(): void {
		const f = hs.mouse.getCurrentScreen()?.fullFrame;
		if (!f) {
			return;
		}
		this.capture([`-R${f.x.toFixed(0)},${f.y.toFixed(0)},${f.w.toFixed(0)},${f.h.toFixed(0)}`]);
	}

	capture(args: string[]): void {
		const now = new Date();
		const pad = (part: number) => String(part).padStart(2, "0");
		const day = [now.getFullYear(), pad(now.getMonth() + 1), pad(now.getDate())].join("-");
		const time = [pad(now.getHours()), pad(now.getMinutes()), pad(now.getSeconds())].join("-");
		const file = `${this.dir}/${day}_${time}.png`;
		hs.task
			.create(SCREENCAPTURE, [...args, file], () => {
				if (!hs.fs.exists(file)) {
					return;
				}
				this.last = file;
				this.copy(file);
			})
			.start();
	}

	copy(file: string): void {
		const png: Uint8Array | null = hs.fs.withFile(file, (handle) => handle.readBytes());
		if (!png) {
			return;
		}
		hs.pasteboard.writeBytes(png, "public.png");
		hs.ui.alert("Screenshot copied").duration(ALERT_SECONDS).show();
	}

	annotateLast(): void {
		if (!this.last) {
			hs.ui.alert("No screenshot yet").duration(ALERT_SECONDS).show();
			return;
		}
		const file = this.last;
		let savedAt = hs.fs.attributes(file)?.modificationDate;
		this.watcher?.destroy();
		this.watcher = hs.fs
			.createPathWatcher(this.dir)
			.setCallback(() => {
				const changedAt = hs.fs.attributes(file)?.modificationDate;
				if (changedAt === undefined || changedAt === savedAt) {
					return;
				}
				savedAt = changedAt;
				this.copy(file);
			})
			.start();
		hs.urlevent.openURLWithBundle(hs.fs.urlFromPath(file), "com.apple.Preview");
	}
}
