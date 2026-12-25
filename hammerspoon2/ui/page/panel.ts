// What the pages of the panels share. A page loads it with a script tag, so
// it has no imports or exports, and the page sees every name in it.

interface Window {
	webkit: { messageHandlers: { panel: { postMessage(message: PanelMessage): void } } };
}

interface PanelMessage {
	type: string;
	[field: string]: unknown;
}

// The page must have an element with this id.
const byId = (id: string): HTMLElement => document.getElementById(id)!;

const post = (message: PanelMessage): void => window.webkit.messageHandlers.panel.postMessage(message);

const element = <Tag extends keyof HTMLElementTagNameMap>(tag: Tag, className: string): HTMLElementTagNameMap[Tag] => {
	const node = document.createElement(tag);
	node.className = className;
	return node;
};

// Returns the drawing of the symbol with the id "g-" and name.
const drawing = (name: string): ChildNode => {
	const template = document.createElement("template");
	template.innerHTML = `<svg><use href="#g-${name}"/></svg>`;
	return template.content.firstChild!;
};

// Focuses the search box and says when the page is painted. The second frame
// starts when the first one is on screen.
const reportPaint = (): void => {
	byId("input").focus();
	requestAnimationFrame(() => requestAnimationFrame(() => post({ type: "painted" })));
};
