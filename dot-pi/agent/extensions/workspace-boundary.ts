import { existsSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, isAbsolute, relative, resolve, sep } from "node:path";
import { isToolCallEventType, type ExtensionAPI, type ExtensionContext } from "@earendil-works/pi-coding-agent";

function isWithin(root: string, target: string): boolean {
	const rel = relative(root, target);
	return rel === "" || (rel !== ".." && !rel.startsWith(`..${sep}`) && !isAbsolute(rel));
}

function canonicalizePath(path: string): string {
	const absolute = resolve(path);
	let candidate = absolute;
	while (!existsSync(candidate)) {
		const parent = dirname(candidate);
		if (parent === candidate) return absolute;
		candidate = parent;
	}
	const suffix = relative(candidate, absolute);
	return resolve(realpathSync(candidate), suffix);
}

/** Match the path expansion used by Pi's built-in write/edit tools (~ and @ prefixes). */
function expandPath(cwd: string, path: string): string {
	let value = path.trim();
	if (value.startsWith("~")) value = `${homedir()}${value.slice(1)}`;
	if (value.startsWith("@")) value = value.slice(1);
	return resolve(cwd, value);
}

const safeRoots = ["/tmp", "/var/tmp", "/dev/shm", tmpdir()];

function isSafeRoot(target: string): boolean {
	const canonicalTarget = canonicalizePath(target);
	return safeRoots.some((root) => isWithin(canonicalizePath(root), canonicalTarget));
}

// ---------------------------------------------------------------------------
// Per-project allowlist: directories (and all their children) that are always
// allowed to be modified when working from a given project.
// Stored in ~/.pi/agent/workspace-boundary.json as { projects: { [cwd]: [dir] } }
// ---------------------------------------------------------------------------

const configPath = resolve(homedir(), ".pi", "agent", "workspace-boundary.json");

type Config = { projects: Record<string, string[]> };

function loadConfig(): Config {
	try {
		const parsed = JSON.parse(readFileSync(configPath, "utf8"));
		if (parsed && typeof parsed === "object" && parsed.projects && typeof parsed.projects === "object") return parsed;
	} catch {
		// Missing or invalid config: treat as empty.
	}
	return { projects: {} };
}

function saveConfig(config: Config): void {
	mkdirSync(dirname(configPath), { recursive: true });
	writeFileSync(configPath, `${JSON.stringify(config, null, 2)}\n`);
}

function projectKey(cwd: string): string {
	return canonicalizePath(cwd);
}

function getAllowedDirs(cwd: string): string[] {
	return loadConfig().projects[projectKey(cwd)] ?? [];
}

function addAllowedDir(cwd: string, dir: string): string {
	const canonical = canonicalizePath(dir);
	const config = loadConfig();
	const key = projectKey(cwd);
	const dirs = config.projects[key] ?? [];
	if (!dirs.includes(canonical)) dirs.push(canonical);
	config.projects[key] = dirs.sort();
	saveConfig(config);
	return canonical;
}

function removeAllowedDir(cwd: string, dir: string): boolean {
	const config = loadConfig();
	const key = projectKey(cwd);
	const dirs = config.projects[key] ?? [];
	const canonical = canonicalizePath(dir);
	const next = dirs.filter((d) => d !== canonical && d !== dir);
	if (next.length === dirs.length) return false;
	if (next.length) config.projects[key] = next;
	else delete config.projects[key];
	saveConfig(config);
	return true;
}

function isAllowedDir(cwd: string, target: string): boolean {
	const dirs = getAllowedDirs(cwd);
	if (!dirs.length) return false;
	const canonicalTarget = canonicalizePath(target);
	return dirs.some((dir) => isWithin(canonicalizePath(dir), canonicalTarget));
}

/**
 * Directory to suggest allowing for a target path (the dir itself, or its parent for files).
 * Never suggests the filesystem root: falls back to the target itself, or undefined if the
 * target is the root.
 */
function suggestedDir(target: string): string | undefined {
	const isRoot = (path: string) => dirname(path) === path;
	let dir: string;
	try {
		dir = existsSync(target) && statSync(target).isDirectory() ? target : dirname(target);
	} catch {
		dir = dirname(target);
	}
	if (!isRoot(dir)) return dir;
	return isRoot(target) ? undefined : target;
}

function isOutsideFrom(cwd: string, from: string, path: string): boolean {
	// Keep the lexical check separate from the real-path check. In particular,
	// a path below cwd must not be treated as outside merely because cwd (or a
	// parent of the path) is a symlink. The real-path check is still needed to
	// prevent a child symlink from escaping the workspace.
	const workspace = resolve(cwd);
	const target = expandPath(from, path);
	if (isSafeRoot(target)) return false;
	if (isAllowedDir(cwd, target)) return false;
	if (!isWithin(workspace, target)) return true;

	return !isWithin(canonicalizePath(workspace), canonicalizePath(target));
}

function isOutside(cwd: string, path: string): boolean {
	return isOutsideFrom(cwd, cwd, path);
}

const safeDevicePaths = ["/dev/null", "/dev/stdout", "/dev/stderr", "/dev/fd/", "/proc/self/fd/"];

function isSafeDevice(path: string): boolean {
	return safeDevicePaths.some((prefix) => path === prefix || (prefix.endsWith("/") && path.startsWith(prefix)));
}

/**
 * Remove heredoc bodies (everything after the line containing `<<DELIM` up to the
 * closing DELIM line), keeping only the shell text. Here-strings (`<<<`) are untouched.
 */
function stripHeredocs(command: string): string {
	const lines = command.split("\n");
	const out: string[] = [];
	const pending: { delim: string; stripTabs: boolean }[] = [];
	const opener = /(?<!<)<<(?!<)(-?)\s*(?:'([^']*)'|"([^"]*)"|\\?([A-Za-z0-9_.-]+))/g;
	for (const line of lines) {
		if (pending.length) {
			const { delim, stripTabs } = pending[0];
			if ((stripTabs ? line.replace(/^\t+/, "") : line) === delim) pending.shift();
			continue;
		}
		out.push(line);
		for (const m of line.matchAll(opener)) {
			pending.push({ delim: m[2] ?? m[3] ?? m[4], stripTabs: m[1] === "-" });
		}
	}
	return out.join("\n");
}

type Word = { value: string; quoted: boolean };
type Segment = { raw: string; words: Word[]; redirects: string[] };

/**
 * Quote-aware split of a shell command into simple-command segments. Splits on
 * unquoted ; | & newline ( ) and backticks (so subshells / command substitutions
 * become their own segments). Output redirect targets are collected separately;
 * input redirects, here-strings and fd duplications are dropped.
 */
function parseShell(command: string): Segment[] {
	const segments: Segment[] = [];
	let raw = "";
	let words: Word[] = [];
	let redirects: string[] = [];
	let word: Word | undefined;
	// What the next completed word is: a normal word, an output redirect target, or skipped.
	let pending: "word" | "redirect" | "skip" = "word";

	const endWord = () => {
		if (!word) return;
		if (pending === "redirect") redirects.push(word.value);
		else if (pending === "word") words.push(word);
		pending = "word";
		word = undefined;
	};
	const endSegment = () => {
		endWord();
		pending = "word";
		if (words.length || redirects.length) segments.push({ raw: raw.trim(), words, redirects });
		raw = "";
		words = [];
		redirects = [];
	};
	const append = (text: string, quoted = false) => {
		word ??= { value: "", quoted: false };
		word.value += text;
		if (quoted) word.quoted = true;
	};

	for (let i = 0; i < command.length; i++) {
		const c = command[i];
		if (c === "'") {
			const end = command.indexOf("'", i + 1);
			const stop = end === -1 ? command.length : end;
			append(command.slice(i + 1, stop), true);
			raw += command.slice(i, stop + 1);
			i = stop;
			continue;
		}
		if (c === '"') {
			let j = i + 1;
			let value = "";
			while (j < command.length && command[j] !== '"') {
				if (command[j] === "\\" && j + 1 < command.length) {
					const next = command[j + 1];
					value += '$`"\\\n'.includes(next) ? next : `\\${next}`;
					j += 2;
				} else value += command[j++];
			}
			append(value, true);
			raw += command.slice(i, j + 1);
			i = j;
			continue;
		}
		if (c === "\\") {
			if (command[i + 1] !== "\n") append(command[i + 1] ?? "", true);
			raw += command.slice(i, i + 2);
			i++;
			continue;
		}
		if (c === ">") {
			// `2>file`: a purely numeric word directly before > is an fd, not an argument.
			if (word && !word.quoted && /^\d+$/.test(word.value)) word = undefined;
			else endWord();
			let j = i + 1;
			if (command[j] === ">" || command[j] === "|") j++;
			if (command[j] === "&") {
				j++;
				pending = "skip"; // >&2 fd duplication
			} else pending = "redirect";
			raw += command.slice(i, j);
			i = j - 1;
			continue;
		}
		if (c === "<") {
			endWord();
			let j = i + 1;
			while (command[j] === "<" || command[j] === "-") j++;
			if (command[j] === "&") j++;
			pending = "skip"; // input / here-string / heredoc delimiter
			raw += command.slice(i, j);
			i = j - 1;
			continue;
		}
		if (c === "&" && command[i + 1] === ">") {
			endWord();
			let j = i + 2;
			if (command[j] === ">") j++;
			pending = "redirect";
			raw += command.slice(i, j);
			i = j - 1;
			continue;
		}
		if (c === "$" && command[i + 1] === "(") {
			endSegment();
			i++;
			continue;
		}
		if (";|&\n()`".includes(c)) {
			endSegment();
			continue;
		}
		if (/\s/.test(c)) {
			endWord();
			raw += c;
			continue;
		}
		if (c === "#" && !word && /(^|\s)$/.test(raw)) {
			// Comment to end of line.
			const end = command.indexOf("\n", i);
			i = (end === -1 ? command.length : end) - 1;
			continue;
		}
		append(c);
		raw += c;
	}
	endSegment();
	return segments;
}

const pathStart = /^(?:\.{1,2}(?:\/|$)|~\/|\$HOME\/|\$\{HOME\}\/|\/)/;

function looksLikePath(value: string): boolean {
	return pathStart.test(value) && !value.includes("://") && !value.startsWith("//") && !isSafeDevice(value);
}

function normalizeHome(value: string): string {
	return value.replace(/^\$\{?HOME\}?\//, "~/");
}

/** Path-looking arguments of a parsed command (excluding sed/perl expressions). */
function argumentPaths(name: string | undefined, args: Word[]): string[] {
	const found: string[] = [];
	const isEditor = name === "sed" || name === "perl";
	let scriptSeen = false;
	for (let i = 0; i < args.length; i++) {
		const value = args[i].value;
		if (isEditor) {
			// macOS `sed -i ''`: empty backup suffix.
			if (value === "-i" && args[i + 1]?.value === "") {
				i++;
				continue;
			}
			// -e EXPR / -pe EXPR / -f SCRIPT: expression or read-only script file.
			if (/^-[A-Za-z]*[ef]$/.test(value)) {
				i++;
				scriptSeen = true;
				continue;
			}
			if (value.startsWith("-")) continue;
			if (!scriptSeen) {
				scriptSeen = true; // first operand is the expression
				continue;
			}
		}
		if (looksLikePath(value)) found.push(normalizeHome(value));
		else {
			// --output=/path, of=/path
			const eq = value.indexOf("=");
			if (eq !== -1 && looksLikePath(value.slice(eq + 1))) found.push(normalizeHome(value.slice(eq + 1)));
		}
	}
	return found;
}

/** Extract explicit path-looking strings from a shell command (used for inline scripts). */
function candidatePaths(command: string): string[] {
	const found = new Set<string>();
	const pattern = /(?:^|[\s"'>,=(:])((?:\.{1,2}(?:\/|$)|~\/|\$HOME\/|\/)[^\s"'`,;()]*)/g;
	for (const match of command.matchAll(pattern)) {
		const candidate = match[1];
		if (candidate.includes("://") || candidate.startsWith("//") || isSafeDevice(candidate)) continue;
		found.add(candidate);
	}
	return [...found];
}

const mutatingCommands = new Set([
	"rm", "rmdir", "mv", "cp", "install", "mkdir", "touch", "chmod", "chown", "ln",
	"truncate", "tee", "sed", "perl", "python", "python3", "node", "ruby", "go",
	"cargo", "npm", "pnpm", "yarn", "git", "make", "dd", "bash", "sh", "zsh", "fish",
]);

const scriptCommands = new Set([
	"bash", "sh", "zsh", "fish", "python", "python3", "node", "perl", "ruby", "php", "lua", "deno", "bun",
]);

const commandPrefixes = new Set(["sudo", "env", "command", "exec", "time", "nice"]);

/** Index of the command word, skipping prefixes like sudo/env and VAR=value assignments. */
function commandIndex(words: Word[]): number {
	let index = 0;
	while (words[index] && commandPrefixes.has(words[index].value.toLowerCase())) index++;
	while (words[index] && /^[A-Za-z_][A-Za-z0-9_]*=/.test(words[index].value)) index++;
	return index;
}

function commandName(word: Word | undefined): string | undefined {
	if (!word) return undefined;
	const name = word.value.toLowerCase();
	return name.split("/").pop() || name;
}

const gitMutating = /^(?:clean|reset|checkout|restore|apply|merge|rebase|stash|commit|add|rm|mv|push|pull|fetch|clone|init)$/i;

function commandIsMutating(command: string | undefined, args: Word[]): boolean {
	if (!command || !mutatingCommands.has(command)) return false;
	if (command === "sed" || command === "perl") return args.some((a) => /^-[^-\s]*i/.test(a.value));
	if (command === "git") {
		for (let i = 0; i < args.length; i++) {
			const value = args[i].value;
			if (/^(?:-C|-c|--git-dir|--work-tree|--namespace)$/.test(value)) i++;
			else if (!value.startsWith("-")) return gitMutating.test(value);
		}
		return false;
	}
	return true;
}

/** Scripts have no reliably parseable file arguments; require a write hint as well. */
function hasWriteHint(command: string | undefined, segment: string): boolean {
	if (!command || !scriptCommands.has(command)) return true;
	const openForWrite = /open\s*\([^)]*['"][waxr+]+['"]/i.test(segment);
	return openForWrite || /(?:write|mkdir|makedirs|unlink|remove|rmtree|copy|move|rename|chmod|chown|symlink|touch|create|dump|save|append|>\s*['"]?\/)/i.test(segment);
}

/** True only when a command explicitly targets a path outside the workspace. */
function bashMayModifyOutside(cwd: string, command: string): boolean {
	return bashOutsideTargets(cwd, command).length > 0;
}

/** Absolute paths outside the workspace that a command appears to modify. */
function bashOutsideTargets(cwd: string, command: string): string[] {
	const targets = new Set<string>();
	let effectiveCwd = resolve(cwd);

	// Heredoc bodies are data (often code containing `/regex/` or URL-ish text),
	// not shell. Only scan the shell part; the redirect/command on the `<<` line
	// (e.g. `cat > /etc/x <<EOF`) is still checked below.
	const shell = stripHeredocs(command);

	for (const segment of parseShell(shell)) {
		const index = commandIndex(segment.words);
		const name = commandName(segment.words[index]);
		// The executable itself (possibly a full path like /usr/bin/sed) is not an operand.
		const args = segment.words.slice(index + 1);
		const redirects = segment.redirects.filter((path) => !isSafeDevice(path)).map(normalizeHome);

		if (name === "cd") {
			const target = args.find((word) => !word.value.startsWith("-"));
			if (target) effectiveCwd = expandPath(effectiveCwd, normalizeHome(target.value));
			continue;
		}

		for (const path of redirects) if (isOutsideFrom(cwd, effectiveCwd, path)) targets.add(expandPath(effectiveCwd, path));

		if (!commandIsMutating(name, args)) continue;
		if (!hasWriteHint(name, segment.raw)) continue;

		if (name === "cp" || name === "install" || name === "mv") {
			// Only the final argument can create or modify a file outside the
			// workspace; earlier arguments are read-only sources.
			const destination = args.filter((word) => !word.value.startsWith("-")).at(-1)?.value;
			if (destination && isOutsideFrom(cwd, effectiveCwd, normalizeHome(destination))) {
				targets.add(expandPath(effectiveCwd, normalizeHome(destination)));
			}
			continue;
		}

		// Inline scripts (python -c "open('/x','w')") hide paths inside a quoted
		// argument, so scan their text; otherwise only whole arguments count.
		const paths = scriptCommands.has(name!)
			? candidatePaths(args.map((a) => a.value).join(" "))
			: argumentPaths(name, args);
		for (const path of paths) if (isOutsideFrom(cwd, effectiveCwd, path)) targets.add(expandPath(effectiveCwd, path));

		// A mutating command with no explicit path operates in effectiveCwd.
		// If that directory is outside the workspace, the operation is outside.
		if (paths.length === 0 && redirects.length === 0 && isOutside(cwd, effectiveCwd)) targets.add(effectiveCwd);
	}
	return [...targets];
}

function explainCommand(command: string): string {
	if (/\b(?:rm|rmdir|delete|unlink)\b/i.test(command)) {
		return "It may remove files or directories outside the workspace.";
	}
	if (/\bmv\b/i.test(command)) {
		return "It may move or rename files outside the workspace.";
	}
	if (/\b(?:cp|install)\b/i.test(command)) {
		return "It may copy or install files outside the workspace.";
	}
	if (/\b(?:mkdir|touch|truncate|tee)\b/i.test(command)) {
		return "It may create or modify files outside the workspace.";
	}
	if (/\b(?:chmod|chown|ln)\b/i.test(command)) {
		return "It may change permissions, ownership, or links outside the workspace.";
	}
	if (/>>?>?\s*[^&\s]/.test(command) || /\b(?:sed|perl|python|node|ruby)\b/i.test(command)) {
		return "It may write to files outside the workspace.";
	}
	return "It may run a shell operation that changes files outside the workspace.";
}

const ALLOW_ONCE = "Allow once";
const BLOCK = "Block";
const ALLOW_OTHER = "Always allow another directory…";
const alwaysLabel = (dir: string) => `Always allow ${dir} (and children) in this project`;

async function confirmOutside(
	ctx: ExtensionContext,
	description: string,
	explanation: string,
	targets: string[],
	action = "modification",
): Promise<boolean> {
	if (!ctx.hasUI) return false;

	const dirs = [...new Set(targets.map((t) => suggestedDir(t)).filter((d): d is string => !!d))];
	const options = [ALLOW_ONCE, ...dirs.map(alwaysLabel), ALLOW_OTHER, BLOCK];
	const choice = await ctx.ui.select(
		`Allow ${action} outside the workspace?\n\n${explanation}\n\n${description}\n\nWorkspace: ${ctx.cwd}`,
		options,
	);
	if (!choice || choice === BLOCK) return false;
	if (choice === ALLOW_ONCE) return true;

	if (choice === ALLOW_OTHER) {
		const input = await ctx.ui.input("Directory to always allow (and its children):", dirs[0] ?? "");
		if (!input?.trim()) return false;
		const saved = addAllowedDir(ctx.cwd, expandPath(ctx.cwd, input));
		ctx.ui.notify(`Always allowed in this project: ${saved}`, "info");
		// Only proceed if the new rule actually covers every target.
		return targets.every((t) => isAllowedDir(ctx.cwd, t));
	}

	const dir = dirs.find((d) => choice === alwaysLabel(d));
	if (!dir) return false;
	const saved = addAllowedDir(ctx.cwd, dir);
	ctx.ui.notify(`Always allowed in this project: ${saved}`, "info");
	return true;
}

export { isOutside, bashMayModifyOutside, bashOutsideTargets };

export default function (pi: ExtensionAPI) {
	pi.registerCommand("allow-dir", {
		description: "Always allow modifying a directory (and its children) from this project",
		handler: async (args, ctx) => {
			let dir = args?.trim();
			if (!dir && ctx.hasUI) dir = (await ctx.ui.input("Directory to always allow (and its children):", ""))?.trim();
			if (!dir) return ctx.ui.notify("Usage: /allow-dir <path>", "warning");
			const saved = addAllowedDir(ctx.cwd, expandPath(ctx.cwd, dir));
			ctx.ui.notify(`Always allowed in this project: ${saved}`, "info");
		},
	});

	pi.registerCommand("disallow-dir", {
		description: "Remove a directory from this project's always-allowed list",
		handler: async (args, ctx) => {
			let dir = args?.trim();
			const dirs = getAllowedDirs(ctx.cwd);
			if (!dir && ctx.hasUI && dirs.length) dir = await ctx.ui.select("Remove which allowed directory?", dirs);
			if (!dir) return ctx.ui.notify("No allowed directories to remove", "info");
			const removed = removeAllowedDir(ctx.cwd, expandPath(ctx.cwd, dir));
			ctx.ui.notify(removed ? `Removed: ${dir}` : `Not in allowed list: ${dir}`, removed ? "info" : "warning");
		},
	});

	pi.registerCommand("allowed-dirs", {
		description: "List directories always allowed from this project",
		handler: async (_args, ctx) => {
			const dirs = getAllowedDirs(ctx.cwd);
			ctx.ui.notify(
				dirs.length
					? `Always allowed from ${ctx.cwd}:\n${dirs.map((d) => `  ${d}`).join("\n")}`
					: "No always-allowed directories for this project",
				"info",
			);
		},
	});

	pi.on("tool_call", async (event, ctx) => {
		if (isToolCallEventType("read", event)) {
			const path = event.input.path;
			if (isOutside(ctx.cwd, path)) {
				const allowed = await confirmOutside(
					ctx,
					`read: ${path}`,
					`This will read a file outside the workspace: ${path}`,
					[expandPath(ctx.cwd, path)],
					"reading",
				);
				if (!allowed) return { block: true, reason: `Read outside workspace blocked: ${path}` };
			}
			return;
		}

		if (isToolCallEventType("write", event) || isToolCallEventType("edit", event)) {
			const path = event.input.path;
			if (isOutside(ctx.cwd, path)) {
				const allowed = await confirmOutside(
					ctx,
					`${event.toolName}: ${path}`,
					`This will modify a file outside the workspace: ${path}`,
					[expandPath(ctx.cwd, path)],
				);
				if (!allowed) return { block: true, reason: `Modification outside workspace blocked: ${path}` };
			}
			return;
		}

		if (isToolCallEventType("bash", event)) {
			const targets = bashOutsideTargets(ctx.cwd, event.input.command);
			if (!targets.length) return;
			const allowed = await confirmOutside(ctx, `bash: ${event.input.command}`, explainCommand(event.input.command), targets);
			if (!allowed) return { block: true, reason: "Possible modification outside workspace blocked" };
		}
	});
}
