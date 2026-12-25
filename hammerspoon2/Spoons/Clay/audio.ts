import { DelayedTimer } from "./delayed";

const SETTLE_DELAY = 1;

export interface AudioFavorites {
	input: string[];
	output: string[];
}

const favorites: AudioFavorites = { input: [], output: [] };

function firstConnected(names: string[], devices: HSAudioDevice[]): HSAudioDevice | null {
	for (const name of names) {
		const device = devices.find((candidate) => candidate.name === name);
		if (device) return device;
	}
	return null;
}

function useFavorites(): void {
	firstConnected(favorites.input, hs.audiodevice.allInputDevices())?.setDefaultInputDevice();
	firstConnected(favorites.output, hs.audiodevice.allOutputDevices())?.setDefaultOutputDevice();
}

const settleTimer = new DelayedTimer(SETTLE_DELAY, useFavorites);

function useFavoritesSoon(): void {
	settleTimer.start();
}

export const audio = {
	// Each list has device names as shown in the Sound settings, best first. Either
	// list can be left out.
	prefer(devices: Partial<AudioFavorites>): void {
		favorites.input = devices.input ?? [];
		favorites.output = devices.output ?? [];
	},

	start(): void {
		if (favorites.input.length === 0 && favorites.output.length === 0) return;
		hs.audiodevice.on("dev+", useFavoritesSoon);
		hs.audiodevice.on("dev-", useFavoritesSoon);
		useFavoritesSoon();
	},
};
