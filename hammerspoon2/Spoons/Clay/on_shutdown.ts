type ShutdownReason = "reload" | "quit";

// Runs fn just before Hammerspoon reloads its config or quits.
export function onShutdown(fn: (reason: ShutdownReason) => void): void {
	const previous = hs.onShutdown;
	hs.onShutdown = (reason) => {
		fn(reason);
		previous?.(reason);
	};
}
