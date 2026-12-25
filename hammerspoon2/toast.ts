// Small card at the top of the screen for short messages. The first line of a
// message is the title, the other lines are smaller and lighter below it.

const DEFAULT_SECONDS = 2;
const FADE_SECONDS = 0.18;
const RADIUS = 14;
const PADDING = { x: 20, y: 13 };
const TITLE_GAP = 4;
const MAX_TEXT_WIDTH = 520;
const SCREEN_TOP = 16;
const STACK_GAP = 10;
// Room around the card for its shadow.
const MARGIN = 40;
// A canvas has no shadows, so this one is a pile of faint cards of growing size.
const SHADOW = { blur: 24, drop: 8, layers: 16 };

type Font = Pick<HSCanvasElement, "textSize" | "textWeight">;

const TITLE_FONT: Font = { textSize: 15, textWeight: "semibold" };
const DETAIL_FONT: Font = { textSize: 13, textWeight: "regular" };

interface Theme {
	top: HSCanvasColor;
	bottom: HSCanvasColor;
	edge: HSCanvasColor;
	title: HSCanvasColor;
	detail: HSCanvasColor;
	shadow: { white: number; alpha: number };
}

const THEMES: Record<"light" | "dark", Theme> = {
	light: {
		top: { hex: "#fcfcfd", alpha: 0.985 },
		bottom: { hex: "#f5f5f7", alpha: 0.985 },
		edge: { white: 0, alpha: 0.13 },
		title: { hex: "#1b1b1f" },
		detail: { hex: "#6b6b73" },
		shadow: { white: 0, alpha: 0.28 },
	},
	dark: {
		top: { hex: "#26262a", alpha: 0.985 },
		bottom: { hex: "#1d1d20", alpha: 0.985 },
		edge: { white: 1, alpha: 0.13 },
		title: { hex: "#f2f2f5" },
		detail: { hex: "#a2a2ab" },
		shadow: { white: 0, alpha: 0.5 },
	},
};

interface TextBlock {
	text: string;
	font: Font;
	color: HSCanvasColor;
	size: { w: number; h: number };
}

function currentTheme(): Theme {
	return hs.hostinfo.interfaceStyle() === "dark" ? THEMES.dark : THEMES.light;
}

// Never shown. Text can only be measured by a canvas.
const ruler = hs.canvas.create({ x: 0, y: 0, w: 1, h: 1 });

function measure(text: string, font: Font): { w: number; h: number } {
	const size = ruler.minimumTextSize(font, text) as { w: number; h: number };
	return { w: Math.ceil(size.w), h: Math.ceil(size.h) };
}

// Breaks lines between words so they fit in MAX_TEXT_WIDTH. A single word that is
// wider stays whole.
function wrap(text: string, font: Font): string {
	const lines: string[] = [];
	for (const paragraph of text.split("\n")) {
		let line = "";
		for (const word of paragraph.match(/\S+/g) ?? []) {
			let longer = line === "" ? word : `${line} ${word}`;
			if (line !== "" && measure(longer, font).w > MAX_TEXT_WIDTH) {
				lines.push(line);
				longer = word;
			}
			line = longer;
		}
		lines.push(line);
	}
	return lines.join("\n");
}

function textBlock(text: string, font: Font, color: HSCanvasColor): TextBlock {
	const wrapped = wrap(text, font);
	return { text: wrapped, font, color, size: measure(wrapped, font) };
}

function textBlocks(message: string, theme: Theme): TextBlock[] {
	const [title, ...rest] = message.trim().split("\n");
	const detail = rest.join("\n");
	const blocks = [textBlock(title, TITLE_FONT, theme.title)];
	if (detail !== "") {
		blocks.push(textBlock(detail, DETAIL_FONT, theme.detail));
	}
	return blocks;
}

export class Toast {
	// Toasts on screen, oldest first.
	static visible: Toast[] = [];

	theme = currentTheme();
	blocks: TextBlock[];
	textWidth: number;
	size: { w: number; h: number };
	bottom = 0;
	canvas: HSCanvas | null = null;
	timer: HSTimer | null = null;

	constructor(message: string) {
		this.blocks = textBlocks(message, this.theme);
		this.textWidth = Math.max(...this.blocks.map((block) => block.size.w));
		let height = (this.blocks.length - 1) * TITLE_GAP;
		for (const block of this.blocks) {
			height += block.size.h;
		}
		this.size = { w: this.textWidth + 2 * PADDING.x, h: height + 2 * PADDING.y };
	}

	elements(): HSCanvasElement[] {
		const card = { x: MARGIN, y: MARGIN, w: this.size.w, h: this.size.h };
		const elements: HSCanvasElement[] = [];
		for (let layer = 0; layer < SHADOW.layers; layer++) {
			const grow = SHADOW.blur * (1 - (2 * layer) / SHADOW.layers);
			elements.push({
				type: "rectangle",
				action: "fill",
				frame: {
					x: card.x - grow,
					y: card.y - grow + SHADOW.drop,
					w: card.w + 2 * grow,
					h: card.h + 2 * grow,
				},
				roundedRectRadii: Math.max(RADIUS + grow, 0),
				fillColor: { ...this.theme.shadow, alpha: this.theme.shadow.alpha / SHADOW.layers },
			});
		}
		elements.push({
			type: "rectangle",
			action: "strokeAndFill",
			frame: card,
			roundedRectRadii: RADIUS,
			fillGradient: "linear",
			fillGradientAngle: 90,
			fillGradientColors: [this.theme.top, this.theme.bottom],
			strokeColor: this.theme.edge,
			strokeWidth: 1,
		});
		let y = MARGIN + PADDING.y;
		for (const block of this.blocks) {
			elements.push({
				type: "text",
				text: block.text,
				...block.font,
				textColor: block.color,
				textAlignment: "center",
				frame: { x: MARGIN + PADDING.x, y, w: this.textWidth, h: block.size.h },
			});
			y += block.size.h + TITLE_GAP;
		}
		return elements;
	}

	show(seconds: number): void {
		const screen = hs.screen.main()?.frame;
		if (!screen) {
			return;
		}
		const last = Toast.visible.at(-1);
		const top = last ? last.bottom + STACK_GAP : screen.y + SCREEN_TOP;
		this.bottom = top + this.size.h;
		this.canvas = hs.canvas.create({
			x: Math.floor(screen.x + (screen.w - this.size.w) / 2) - MARGIN,
			y: top - MARGIN,
			w: this.size.w + 2 * MARGIN,
			h: this.size.h + 2 * MARGIN,
		});
		this.canvas.appendElements(this.elements());
		this.canvas.levelValue(hs.canvas.windowLevels.screenSaver);
		this.canvas.behaviorList(["canJoinAllSpaces", "fullScreenAuxiliary", "transient"]);
		// Only a window that does not activate Hammerspoon can be over a full screen app.
		this.canvas.clickActivating(false);
		this.canvas.ignoreMouseEvents(true);
		this.canvas.show(FADE_SECONDS);
		Toast.visible.push(this);
		this.timer = hs.timer.doAfter(seconds, () => this.close());
	}

	close(): void {
		Toast.visible = Toast.visible.filter((toast) => toast !== this);
		this.canvas?.destroy(FADE_SECONDS);
	}
}

// Has the methods of HSUIAlert. A toast has its own look and place, so the ones for
// those change nothing.
class ToastAlert {
	private seconds = DEFAULT_SECONDS;
	private toast: Toast | null = null;

	constructor(private message: string) {}

	duration(seconds: number): this {
		this.seconds = seconds;
		return this;
	}

	font(): this {
		return this;
	}

	padding(): this {
		return this;
	}

	position(): this {
		return this;
	}

	show(): this {
		this.toast = new Toast(this.message);
		this.toast.show(this.seconds);
		return this;
	}

	close(): void {
		this.toast?.timer?.stop();
		this.toast?.close();
	}
}

// Every message in the config and in the Spoons is shown with this function.
hs.ui.alert = (message) => new ToastAlert(String(message)) as unknown as HSUIAlert;
