import { History } from "./history";
import { Panel } from "./panel";
import { Pictures } from "./pictures";
import { Recorder } from "./recorder";

const FOLDER = `${hs.fs.homeDirectory()}/Library/Application Support/Hammerspoon Clipboard`;

export interface Options {
	// path of a script that replaces the picture on the clipboard with its text
	ocrScript: string;
}

// Clipboard history with search, picture previews and joining of several texts.
// Everything copied is kept for two days. Picking an item copies it again and
// pastes it into the app that is in front.
export class Clipboard {
	private panel: Panel;

	constructor(options: Options) {
		const pictures = new Pictures(FOLDER);
		const history = new History(FOLDER, pictures);
		const recorder = new Recorder({ history, pictures });
		recorder.start();
		this.panel = new Panel({ history, pictures, recorder, ocrScript: options.ocrScript });
	}

	toggle(): void {
		this.panel.toggle();
	}
}
