declare module '*?inline' {
	const code: string;
	export default code;
}

declare module '*.wasm.gz' {
	const bytes: Uint8Array<ArrayBuffer>;
	export default bytes;
}
