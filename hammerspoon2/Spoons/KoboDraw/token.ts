import { Util } from "./util";

const FILE_NAME = "local-token";

export type TokenResult = [token: string, error: null] | [token: null, error: string];
export type Headers = Record<string, string>;
export type HeadersResult = [headers: Headers, error: null] | [headers: null, error: string];

// The hub's default data folder, used only when the hub's info cannot be read.
function defaultDir(): string {
	return `${hs.fs.homeDirectory()}/Library/Application Support/kobo-draw`;
}

// The secret in <data-dir>/local-token that every request to the hub's local
// port carries. It is read from the file each time it is used, so a new token
// made with kobodraw-hub token -new is picked up.
export class LocalToken {
	dataDir: string;

	constructor(dataDir?: string | null) {
		this.dataDir = dataDir ?? defaultDir();
	}

	setDir(dataDir?: string | null): void {
		this.dataDir = dataDir ?? defaultDir();
	}

	path(): string {
		return `${this.dataDir}/${FILE_NAME}`;
	}

	// The token with surrounding white space trimmed, or null and the reason it
	// cannot be read.
	read(): TokenResult {
		const path = this.path();
		const file = hs.fs.open(path, "r");
		if (!file) return [null, `cannot read the local token: ${path}: ${hs.fs.lastError?.message}`];
		const text = file.read() ?? "";
		file.close();
		const token = text.trim();
		if (token === "") return [null, `the local token file ${path} is empty`];
		return [token, null];
	}

	// Request headers with the token as a bearer credential, plus the entries
	// of extra. Returns null and the reason when the token cannot be read.
	headers(extra?: Headers | null): HeadersResult {
		const [token, err] = this.read();
		if (token === null) return [null, err];
		return [Util.merged(extra ?? {}, { Authorization: `Bearer ${token}` }), null];
	}
}
