export interface Logger {
	d(...parts: unknown[]): void;
	i(...parts: unknown[]): void;
	w(...parts: unknown[]): void;
	e(...parts: unknown[]): void;
}

export function logger(name: string): Logger {
	const tag = `${name}:`;
	return {
		d: (...parts) => console.debug(tag, ...parts),
		i: (...parts) => console.info(tag, ...parts),
		w: (...parts) => console.warn(tag, ...parts),
		e: (...parts) => console.error(tag, ...parts),
	};
}
