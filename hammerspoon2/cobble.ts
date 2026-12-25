import { logger } from "./Spoons/Clay/log";

const log = logger("cobble");

const PROGRAM = `${hs.fs.homeDirectory()}/.local/bin/cobble`;
const RESTART_SECONDS = 10;
const STEADY_SECONDS = 60;

export function startCobble(vault: string): void {
	if (!hs.fs.exists(PROGRAM)) {
		log.w(`${PROGRAM} is not installed`);
		return;
	}
	const started = Date.now();
	const onExit = () => {
		const again = Date.now() - started > STEADY_SECONDS * 1000;
		hs.notify.show(
			again ? "Cobble stopped, starting it again" : "Cobble does not start",
			"The Hammerspoon console says why.",
		);
		if (again) {
			hs.timer.doAfter(RESTART_SECONDS, () => startCobble(vault));
		}
	};
	hs.task.create(PROGRAM, [vault], onExit, null, (_stream, data) => log.i(data.trimEnd())).start();
}
