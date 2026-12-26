// Closes a console that was left open behind other apps, because showing a panel
// also brings it on screen. hs.closeConsole() does nothing while Hammerspoon is
// hidden, so this presses the close button of the window.
export function closeConsoleBehind(): void {
	const app = hs.application.fromPID(hs.appinfo.pid);
	if (!app || app.isActive) {
		return;
	}
	const windows: HSAXElement[] = app.axElement()?.attributeValue("AXWindows") ?? [];
	const window = windows.find((candidate) => candidate.title === "Console");
	const button: HSAXElement | null = window?.attributeValue("AXCloseButton") ?? null;
	button?.performAction("AXPress");
}
