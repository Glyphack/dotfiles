const MUTED_ICON = "NSTouchBarAudioInputMuteTemplate";
const WITHOUT_MUTE_KEY = "clay.micMute.withoutMute";

let menubar: HSMenuBarItem | null = null;

// Uids of microphones that stayed live after being muted. A microphone without a
// mute switch always reads as not muted, so the set is stored to survive a reload.
const withoutMute = new Set<string>(hs.userdefaults.get(WITHOUT_MUTE_KEY) ?? []);

function saveWithoutMute(): void {
	hs.userdefaults.set(WITHOUT_MUTE_KEY, [...withoutMute]);
}

// Input devices that are real microphones. Virtual devices such as BlackHole
// carry sound between apps, so muting them would silence that sound.
function microphones(): HSAudioDevice[] {
	return hs.audiodevice.allInputDevices().filter((device) => device.transportType !== "virtual");
}

function isMuted(): boolean {
	let muted = false;
	for (const device of microphones()) {
		if (device.inputMuted) {
			muted = true;
			if (withoutMute.delete(device.uid)) saveWithoutMute();
		} else if (!withoutMute.has(device.uid)) {
			return false;
		}
	}
	return muted;
}

function showIcon(): void {
	if (menubar) return;
	menubar = hs.menubar.create();
	const icon = HSImage.fromName(MUTED_ICON);
	if (icon) {
		menubar.setIcon(icon);
	} else {
		menubar.title = "MIC OFF";
	}
}

function hideIcon(): void {
	menubar?.destroy();
	menubar = null;
}

function updateMenubar(): void {
	if (isMuted()) {
		showIcon();
	} else {
		hideIcon();
	}
}

function setMuted(muted: boolean): void {
	for (const device of microphones()) {
		device.inputMuted = muted;
		if (!muted || device.inputMuted || withoutMute.has(device.uid)) continue;
		withoutMute.add(device.uid);
		saveWithoutMute();
	}
	updateMenubar();
}

export const micMute = {
	mute(): void {
		setMuted(true);
	},

	unmute(): void {
		setMuted(false);
	},

	toggle(): void {
		if (isMuted()) {
			micMute.unmute();
		} else {
			micMute.mute();
		}
	},
};

// A microphone that was connected before can be the same object with its listener
// still on it, so that one is taken off first.
function watchMicrophones(): void {
	for (const device of microphones()) {
		device.off("min", updateMenubar);
		device.on("min", updateMenubar);
	}
	updateMenubar();
}

hs.audiodevice.on("dev+", watchMicrophones);
hs.audiodevice.on("dev-", updateMenubar);
watchMicrophones();
