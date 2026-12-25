import { List, type Options } from "./list";
import { Panel } from "./panel";

// One search box for open windows, tabs, apps, scripts and bookmarks. Picking a
// row switches to it, opens it or runs it.
export class Launcher {
	private panel: Panel;

	constructor(options: Options) {
		this.panel = new Panel(new List(options));
	}

	toggle(): void {
		this.panel.toggle();
	}
}
