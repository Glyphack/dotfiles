import { logger } from "../../Spoons/Clay/log";
import type { Choice } from "../list";

// Prints the path of every app in these folders and in the folders directly inside
// them, such as Utilities. The folder with Finder otherwise holds only background
// helpers, so Finder is named itself.
const FIND_APPS =
	"find /Applications ~/Applications /System/Applications /System/Library/CoreServices/Applications" +
	" /System/Library/CoreServices/Finder.app -maxdepth 2 -name '[^.]*.app' -prune";

const log = logger("launcher.apps");

export interface AppChoice extends Choice {
	appPath: string;
	launchPath: string;
}

function choiceFor(path: string): AppChoice {
	// Some apps are links to where macOS keeps them, and the icon of a link has an arrow.
	const realPath = hs.fs.pathToAbsolute(path) ?? path;
	return {
		id: `app:${path}`,
		kind: "app",
		label: "App",
		text: path.replace(/^.*\//, "").replace(/\.app$/, ""),
		detail: "",
		matchDetail: "",
		image: HSImage.iconForFile(realPath),
		appPath: realPath,
		launchPath: path,
	};
}

async function findApps(): Promise<AppChoice[]> {
	// find fails when one of the folders is missing, and still prints the apps in the others.
	const output = await hs.task.shell(FIND_APPS).then(
		(result) => result.stdout,
		(failure: { stdout: string }) => failure.stdout,
	);
	const choices = output.split("\n").filter((path) => path !== "").map(choiceFor);
	choices.sort((a, b) => {
		const first = a.text.toLowerCase();
		const second = b.text.toLowerCase();
		return first < second ? -1 : first > second ? 1 : 0;
	});
	return choices;
}

// Lists the apps that were installed when Hammerspoon started.
export class AppSource {
	// choices of all apps, null until the first load
	choices: Promise<AppChoice[]> | null = null;

	load(done: (choices: AppChoice[]) => void): void {
		this.choices ??= findApps();
		this.choices.then(done);
	}

	pick(choice: AppChoice): void {
		if (!hs.urlevent.openURL(hs.fs.urlFromPath(choice.launchPath))) {
			log.w(`could not open ${choice.launchPath}`);
		}
	}
}
