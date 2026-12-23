import { App, Notice, TFile, TFolder, normalizePath } from 'obsidian';

// For using the internal templates plugin by obsidian
declare module 'obsidian' {
	interface TemplatesPluginInstance {
		insertTemplate(file: TFile): Promise<void>;
	}

	interface InternalPlugin {
		enabled: boolean;
		instance?: TemplatesPluginInstance;
	}

	interface App {
		internalPlugins: {
			getPluginById(id: string): InternalPlugin | null;
		};
	}
}

export async function ensureFolder(app: App, folder: string): Promise<void> {
	const path = normalizePath(folder);
	const existing = app.vault.getAbstractFileByPath(path);
	if (existing instanceof TFolder) {
		return;
	}

	await app.vault.createFolder(path);
}

export async function ensureNote(app: App, notePath: string): Promise<TFile> {
	const path = normalizePath(notePath);
	const existing = app.vault.getAbstractFileByPath(path);
	if (existing instanceof TFile) {
		return existing;
	}

	return await app.vault.create(path, '');
}

/**
 * Changes a text file, and makes it when it is missing. The file is read right
 * before it is written, and only written when its text changes.
 */
export async function editFile(
	app: App,
	filePath: string,
	change: (text: string) => string,
): Promise<void> {
	const { vault } = app;
	const path = normalizePath(filePath);
	if (!(await vault.adapter.exists(path))) {
		const text = change('');
		if (text) {
			await vault.create(path, text);
		}
		return;
	}
	const text = await vault.adapter.read(path);
	if (change(text) === text) {
		return;
	}
	const file = vault.getFileByPath(path);
	await (file ? vault.process(file, change) : vault.adapter.process(path, change));
}

/** A path for a note that is not taken yet: Title.md, Title 1.md and so on. */
export async function freePath(app: App, folder: string, name: string): Promise<string> {
	let path = normalizePath(`${folder}/${name}.md`);
	for (let i = 1; await app.vault.adapter.exists(path); i++) {
		path = normalizePath(`${folder}/${name} ${i}.md`);
	}
	return path;
}

export async function insertTemplate(
	app: App,
	templatePath: string,
): Promise<void> {
	const template = app.vault.getAbstractFileByPath(
		normalizePath(templatePath),
	);
	if (!(template instanceof TFile)) {
		new Notice(`Template not found: ${templatePath}`);
		return;
	}

	const templates = app.internalPlugins.getPluginById('templates');
	if (!templates?.enabled || !templates.instance) {
		new Notice('Core templates plugin is not enabled.');
		return;
	}

	await templates.instance.insertTemplate(template);
}
