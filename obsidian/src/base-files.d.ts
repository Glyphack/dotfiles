// esbuild puts the text of a .base file in the bundle.
declare module '*.base' {
	const text: string;
	export default text;
}
