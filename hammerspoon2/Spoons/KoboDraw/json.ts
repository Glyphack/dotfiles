export const JsonReader = {
	// Decodes text. Returns the value and no error, or undefined and an error
	// message. JSON null becomes undefined: a key that holds null is left out
	// and a null in a list leaves a hole.
	decode(text: unknown): [value: unknown, error?: string] {
		if (typeof text !== "string") return [undefined, "not a string"];
		try {
			return [JSON.parse(text, (_key, value) => (value === null ? undefined : value))];
		} catch (error) {
			return [undefined, `json: ${error instanceof Error ? error.message : String(error)}`];
		}
	},
};
