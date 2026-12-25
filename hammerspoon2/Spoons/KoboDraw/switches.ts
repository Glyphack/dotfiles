// An on and off choice saved with hs.userdefaults, so it survives a reload. A
// switch with no saved value has its default.
export class Switch {
	key: string;
	default: boolean;

	constructor(key: string, fallback: boolean) {
		this.key = key;
		this.default = fallback;
	}

	isOn(): boolean {
		const saved: unknown = hs.userdefaults.get(this.key);
		if (saved == null) return this.default;
		return saved === true;
	}

	set(on: unknown): void {
		hs.userdefaults.set(this.key, on === true);
	}
}

export const Switches = {
	// Pen taps and pen scrolls from the tablet act as the Mac's mouse.
	mouse: new Switch("kobodraw.allowMouse", false),
	// The tablet may ask for a picture of the screen inside the frame. Off
	// until it is turned on; a choice saved before stays as it was.
	screen: new Switch("kobodraw.allowScreen", false),
	// The tablet streams pen hover positions for the cursor on the overlay.
	hover: new Switch("kobodraw.hover", true),
};
