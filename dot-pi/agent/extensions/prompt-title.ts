/**
 * Terminal title shows the start of the last prompt, e.g. "π - fix the login redirect…",
 * instead of pi's default "π - <cwd>". Falls back to the default until a prompt exists.
 */

import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const MAX_CHARS = 40;

function snippet(text: string): string {
	const oneLine = text.replace(/\s+/g, " ").trim();
	return oneLine.length > MAX_CHARS ? `${oneLine.slice(0, MAX_CHARS - 1).trimEnd()}…` : oneLine;
}

function lastPromptInSession(ctx: ExtensionContext): string | undefined {
	const branch = ctx.sessionManager.getBranch();
	for (let i = branch.length - 1; i >= 0; i--) {
		const entry = branch[i];
		if (entry.type !== "message" || entry.message.role !== "user") continue;
		const { content } = entry.message;
		const text =
			typeof content === "string"
				? content
				: content.map((part) => (part.type === "text" ? part.text : "")).join(" ");
		if (text.trim()) return text;
	}
	return undefined;
}

export default function (pi: ExtensionAPI) {
	let lastPrompt: string | undefined;

	// Pi rewrites the title itself on session start and rename, so apply ours after it.
	function applyTitle(ctx: ExtensionContext) {
		if (!lastPrompt) return;
		const title = `π - ${snippet(lastPrompt)}`;
		setTimeout(() => ctx.ui.setTitle(title), 0);
	}

	pi.on("session_start", async (_event, ctx) => {
		lastPrompt = lastPromptInSession(ctx);
		applyTitle(ctx);
	});

	pi.on("session_info_changed", async (_event, ctx) => {
		applyTitle(ctx);
	});

	pi.on("input", async (event, ctx) => {
		if (event.source !== "extension" && event.text.trim()) {
			lastPrompt = event.text;
			applyTitle(ctx);
		}
		return { action: "continue" };
	});
}
