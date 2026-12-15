#!/usr/bin/env python3
"""A readable cheat sheet of your Rex key bindings, for a prefix-? popup.

A Rex take on https://github.com/james1236/tmux-cheatsheet. The bindings are
detected from `rex keymap --json` (everything init.lua binds), grouped by
category and given short descriptions. Rex's own built-in Mac shortcuts and
copy-mode keys are listed too, minus any that init.lua takes over.

Keys:  m  show / hide the rarer keys     j k space  scroll (when it overflows)
       y  switch between the Rex keys and the Yazi page
       any other key closes the sheet

Describing a key yourself: end its rex.bind line in init.lua with a comment.

    rex.bind("ctrl+b>p", "last_session") -- cheat: last session
    rex.bind("ctrl+b>g", "lazygit")      -- cheat: Git: lazygit
    rex.bind("ctrl+b>;", "pane.zoom")    -- cheat: Reminder:
    rex.bind("alt+3", "pane.send_key", { key = "shift+3" }) -- cheat: rare; type #

"Section: text" files the key under Section (a new name makes a new section),
"Section:" alone moves it without changing the description. Add "rare" to hide
it until m is pressed, "everyday" to always show it, "hide" to leave it out.

Testing:  cheatsheet.py --print [--all] [--yazi] [--size 120x40] [--no-color]
Sizing:   cheatsheet.py --bounds 380x110   (window cols x rows -> layer bounds)
Runs on the Python 3.9 that ships with macOS; uses only the standard library.
"""

import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys

def find_rex():
    """The rex CLI. When init.lua runs this with rex.exec (--bounds), PATH is
    the bare system one, so look in the usual install places too."""
    found = shutil.which("rex")
    if found:
        return found
    for path in ("~/.local/bin/rex", "/opt/homebrew/bin/rex", "/usr/local/bin/rex"):
        path = os.path.expanduser(path)
        if os.access(path, os.X_OK):
            return path
    return "rex"


REX = find_rex()

# ── Key names ────────────────────────────────────────────────────────────────

MOD_ALIASES = {
    "ctrl": "ctrl", "control": "ctrl",
    "alt": "alt", "opt": "alt", "option": "alt",
    "shift": "shift",
    "cmd": "cmd", "command": "cmd", "super": "cmd", "meta": "cmd", "win": "cmd",
}
MOD_ORDER = ["ctrl", "alt", "shift", "cmd"]  # the order macOS menus use
MOD_SYMBOL = {"ctrl": "⌃", "alt": "⌥", "shift": "⇧", "cmd": "⌘"}
SHIFTED = dict(zip("1234567890-=[]\\;',./`", "!@#$%^&*()_+{}|:\"<>?~"))
KEY_NAMES = {
    "left": "←", "right": "→", "up": "↑", "down": "↓",
    "enter": "⏎", "return": "⏎", "escape": "esc", "esc": "esc",
    "backspace": "⌫", "delete": "⌦", "pageup": "pgup", "pagedown": "pgdn",
}
CODE_NAMES = {
    "slash": "/", "backslash": "\\", "comma": ",", "period": ".", "semicolon": ";",
    "quote": "'", "backquote": "`", "minus": "-", "equal": "=",
    "bracketleft": "[", "bracketright": "]", "space": "space", "enter": "enter",
    "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
}
DIRECTION_RANK = {"left": 0, "down": 1, "up": 2, "right": 3}  # h j k l


def parse_key(key):
    """'alt+Shift+cmd+[Digit1]' -> ({'alt', 'shift', 'cmd'}, '1')."""
    parts = key.split("+")
    name = parts[-1] or "+"
    mods = {MOD_ALIASES.get(p.lower(), p.lower()) for p in parts[:-1] if p}
    m = re.match(r"^\[(\w+)\]$", name)
    if m:
        code = m.group(1)
        if code.startswith("Digit") or code.startswith("Key"):
            name = code[-1]
        else:
            name = CODE_NAMES.get(code.lower(), code.lower())
    return mods, name if len(name) == 1 else name.lower()


def mod_symbols(mods):
    return "".join(MOD_SYMBOL[m] for m in MOD_ORDER if m in mods)


def show_key(key):
    """A key as a person reads it: shift+/ -> ?, shift+a -> A, alt+shift+h -> ⌥⇧h."""
    mods, name = parse_key(key)
    if mods == {"shift"} and len(name) == 1:
        if name.isalpha():
            return name.upper()
        if name in SHIFTED:
            return SHIFTED[name]
    return mod_symbols(mods) + KEY_NAMES.get(name, name.lower() if len(name) > 1 else name)


def show_keys(keys):
    """Several keys in one cell: ⌃hjkl, 1-9, ( ), ⌥0 ⌥9 ⌥8."""
    shown = [show_key(k) for k in keys]
    if len(keys) < 2:
        return "".join(shown)
    parsed = [parse_key(k) for k in keys]
    mods = parsed[0][0]
    names = [n for _, n in parsed]
    if any(m != mods for m, _ in parsed):
        return " ".join(shown)
    if "shift" not in mods and len(names) >= 3 and all(n.isdigit() for n in names):
        nums = [int(n) for n in names]
        if nums == list(range(nums[0], nums[0] + len(nums))):
            return "%s%d-%d" % (mod_symbols(mods), nums[0], nums[-1])
    if all(n in "hjkl" and len(n) == 1 for n in names):  # vim directions
        if mods == {"shift"}:
            return "".join(names).upper()
        return mod_symbols(mods) + "".join(names)
    if set(names) == {"left", "right", "up", "down"}:
        return mod_symbols(mods) + "arrows"
    return " ".join(shown)


# ── Descriptions ─────────────────────────────────────────────────────────────

# action: (section, description). {direction} and {index} come from the
# binding's args; keys that differ only in those are merged into one row
# ("⌃hjkl  move to pane"), and the placeholder is dropped or becomes the range.
ACTIONS = {
    "pane.focus": ("Panes", "move to pane {direction}"),
    "pane.split": ("Panes", "split pane {direction}"),
    "pane.split.auto": ("Panes", "split pane, best fit"),
    "pane.resize": ("Panes", "resize pane {direction}"),
    "pane.move": ("Panes", "move pane {direction}"),
    "pane.zoom": ("Panes", "zoom pane"),
    "pane.close": ("Panes", "close pane"),
    "pane.close_others": ("Panes", "close other panes"),
    "pane.float": ("Panes", "float / tile pane"),
    "pane.new_floating": ("Panes", "new floating pane"),
    "pane.balance": ("Panes", "balance splits"),
    "pane.rename": ("Panes", "rename pane"),
    "pane.move_to_new_tab": ("Panes", "pane to its own tab"),
    "pane.move_to_tab": ("Panes", "move pane to a tab"),
    "pane.go_to": ("Sessions", "go to anything"),
    "pane.go_to_directory": ("Misc", "go to directory"),
    "pane.insert_path": ("Misc", "insert a path"),
    "pane.copy_mode.enter": ("Copy", "copy mode"),
    "pane.paste": ("Copy", "paste"),
    "pane.send_key": ("Misc", "send {key}"),
    "client.tab.new": ("Tabs", "new tab"),
    "client.tab.close": ("Tabs", "close tab"),
    "client.tab.rename": ("Tabs", "rename tab"),
    "client.tab.goto": ("Tabs", "go to tab {index}"),
    "client.tab.move": ("Tabs", "move tab {direction}"),
    "client.close": ("Panes", "close pane / tab / window"),
    "session.switch": ("Sessions", "session list"),
    "session.new": ("Sessions", "new session"),
    "session.rename": ("Sessions", "rename session"),
    "session.close": ("Sessions", "close session"),
    "session.undo_close": ("Sessions", "reopen closed pane"),
    "client.palette.toggle": ("Misc", "command palette"),
    "client.config.reload": ("Misc", "reload config"),
    "client.key_hints.show": ("Misc", "show the next keys"),
    "client.settings": ("Misc", "settings"),
    "client.sidebar.toggle": ("View", "show / hide sidebar"),
    "client.find.open": ("View", "find"),
    "client.quick_look": ("View", "Quick Look"),
}
# Actions that read best as one row: (actions, words for each, before, after)
PAIRS = [
    (["session.previous", "session.next"], ["prev", "next"], "", " session"),
    (["client.tab.previous", "client.tab.next"], ["prev", "next"], "", " tab"),
    (["pane.focus_previous", "pane.focus_next"], ["prev", "next"], "", " pane"),
    (["client.prompt.previous", "client.prompt.next"], ["prev", "next"], "", " prompt"),
    (["client.find.next", "client.find.previous"], ["next", "prev"], "find ", ""),
    (["client.font.increase", "client.font.decrease", "client.font.reset"],
     ["bigger", "smaller", "reset"], "font ", ""),
]
PAIR_SECTION = {" session": "Sessions", " tab": "Tabs", " pane": "Panes"}
PAIR_PART = {}
PAIRS_WORDS = {}
for _actions, _words, _before, _after in PAIRS:
    for _i, _a in enumerate(_actions):
        PAIR_PART[_a] = (_actions, _words[_i], _before, _after)
        PAIRS_WORDS[_a] = _words[_i]
        # On its own, each reads "next session", "font bigger" and so on.
        ACTIONS.setdefault(_a, (PAIR_SECTION.get(_after, "View"),
                                _before + _words[_i] + _after))
RARE_ACTIONS = {"client.font.increase", "client.font.decrease", "client.font.reset",
                "pane.send_key"}
LUA_SECTIONS = {"pane": "Panes", "panes": "Panes", "tab": "Tabs", "tabs": "Tabs",
                "window": "Tabs", "session": "Sessions", "sessions": "Sessions",
                "view": "View", "help": "Misc", "copy": "Copy", "agent": "Agents",
                "agents": "Agents", "misc": "Misc", "actions": "Misc"}
KEEP_CAPS = {"Claude", "Pi", "Neovim", "Rex", "Git", "GitHub", "Vim", "Lua", "Quick", "Look"}

# Rex's built-in Mac shortcuts worth knowing (from the Mac Actions reference),
# shown with m. A key init.lua binds is left out, since it no longer does this.
BUILTIN = [
    ("Built-in: panes", [
        (["cmd+d", "shift+cmd+d"], "split right / down"),
        (["cmd+enter"], "split pane, best fit"),
        (["alt+cmd+left", "alt+cmd+down", "alt+cmd+up", "alt+cmd+right"], "move to pane"),
        (["cmd+[", "cmd+]"], "prev / next pane"),
        (["alt+cmd+[", "alt+cmd+]"], "back / forward through panes"),
        (["alt+shift+cmd+left", "alt+shift+cmd+down", "alt+shift+cmd+up",
          "alt+shift+cmd+right"], "move pane"),
        (["shift+cmd+enter"], "zoom pane"),
        (["alt+cmd+enter"], "float / tile pane"),
        (["alt+cmd+m"], "minimize floating pane"),
        (["cmd+w"], "close pane"),
        (["shift+cmd+t"], "reopen closed pane"),
        (["shift+cmd+c"], "copy mode"),
    ]),
    ("Built-in: tabs & sessions", [
        (["cmd+t"], "new tab"),
        (["alt+cmd+w"], "close tab"),
        (["cmd+1", "cmd+2", "cmd+3", "cmd+4", "cmd+5", "cmd+6", "cmd+7", "cmd+8", "cmd+9"],
         "go to tab"),
        (["ctrl+shift+tab", "ctrl+tab"], "prev / next tab"),
        (["ctrl+shift+up", "ctrl+shift+down"], "move tab back / forward"),
        (["alt+cmd+u"], "mark tab unread"),
        (["cmd+n"], "new session"),
        (["alt+cmd+n"], "new session on a host"),
        (["cmd+k"], "session list"),
        (["cmd+p"], "go to anything"),
        (["shift+cmd+n"], "new window"),
    ]),
    ("Built-in: view & misc", [
        (["shift+cmd+p"], "command palette"),
        (["cmd+,"], "settings"),
        (["cmd+f", "cmd+g"], "find / find next"),
        (["cmd+up", "cmd+down"], "prev / next prompt"),
        (["cmd+home", "cmd+end"], "scroll to top / bottom"),
        (["shift+cmd+g"], "go to directory"),
        (["ctrl+cmd+i"], "insert a path"),
        (["cmd+y"], "Quick Look"),
        (["cmd+/"], "show / hide sidebar"),
        (["cmd+."], "activity view"),
        (["alt+cmd+t"], "reveal toolbar"),
        (["cmd+=", "cmd+-", "cmd+0"], "font bigger / smaller / reset"),
        (["ctrl+cmd+f"], "full screen"),
    ]),
]
# Rex's built-in copy mode (pane.copy_mode.enter): (keys, description, everyday)
COPY_MODE = [
    (["h", "j", "k", "l"], "move", True),
    (["v", "shift+v", "ctrl+v"], "select chars / lines / block", True),
    (["y", "enter"], "copy & exit", True),
    (["/", "shift+/"], "search down / up", True),
    (["n", "shift+n"], "next / prev match", True),
    (["q", "esc"], "exit copy mode", True),
    (["w", "b", "e"], "word forward / back / end", False),
    (["0", "shift+6", "shift+4"], "line start / text / end", False),
    (["g", "shift+g"], "top / bottom of history", False),
    (["ctrl+u", "ctrl+d"], "half page up / down", False),
    (["f", "t"], "jump to / till a char", False),
    (["o"], "other end of selection", False),
    (["shift+d"], "copy to end of line", False),
]

# The Yazi page (y), from Yazi's default keymap: (section, [(keys, description,
# everyday)]). Keys use the names above; a sequence like "cc" is shown as is.
YAZI = [
    ("Move", [
        (["h", "j", "k", "l"], "parent / down / up / enter", True),
        (["gg", "shift+g"], "top / bottom", True),
        (["shift+h", "shift+l"], "back / forward in history", True),
        (["z"], "jump to a directory (fzf)", True),
        (["shift+z"], "jump to a directory (zoxide)", True),
        (["gh", "gc", "gd"], "home / config / downloads", False),
        (["g space"], "type a path to cd to", False),
    ]),
    ("Select", [
        (["space"], "select file", True),
        (["v"], "visual mode (select a range)", True),
        (["ctrl+a"], "select all", True),
        (["ctrl+r"], "invert selection", False),
    ]),
    ("Files", [
        (["y", "x", "p"], "copy / cut / paste", True),
        (["shift+p"], "paste, overwriting", False),
        (["shift+y", "shift+x"], "cancel copy / cut", False),
        (["d"], "move to trash", True),
        (["shift+d"], "delete permanently", True),
        (["a"], "create (end with / for a dir)", True),
        (["r"], "rename (many: in $EDITOR)", True),
        (["-", "_"], "symlink absolute / relative", False),
    ]),
    ("Search", [
        (["f"], "filter as you type", True),
        (["/", "n", "shift+n"], "find, next / prev match", True),
        (["s"], "search names (fd)", True),
        (["shift+s"], "search contents (rg)", True),
    ]),
    ("Copy paths", [
        (["cc"], "full path", True),
        (["cd"], "directory", True),
        (["cf"], "filename", True),
        (["cn"], "name without extension", False),
    ]),
    ("View & sort", [
        (["."], "show / hide hidden files", True),
        ([",m", ",s", ",n"], "sort: mtime / size / natural (caps reverse)", True),
        ([",b", ",e", ",a", ",r"], "sort: created / ext / a-z / random", False),
        (["mm", "ms", "mp"], "show mtime / size / permissions", False),
        (["shift+k", "shift+j"], "scroll the preview", True),
        (["tab"], "file details", False),
    ]),
    ("Yazi tabs", [
        (["t"], "new tab", True),
        (["1", "2", "3", "4", "5", "6", "7", "8", "9"], "go to tab", True),
        (["[", "]"], "prev / next tab", True),
        (["ctrl+c"], "close tab", False),
    ]),
    ("In ; shell commands", [
        (["%h"], "hovered file", True),
        (["%s"], "selected files (or hovered)", True),
        (["%s1", "%s2"], "first / second selected", False),
    ]),
    ("Other", [
        ([";", "shift+;"], "shell command / and wait", True),
        (["o", "shift+o"], "open / open with…", True),
        (["o"], "on an archive: extract here (7zz)", True),
        (["w"], "task manager", False),
        (["~"], "help (search all keys)", True),
        (["q", "shift+q"], "quit (y: cd there) / don't cd", True),
    ]),
]

SECTION_ORDER = ["Tabs", "Panes", "Sessions", "Copy", "Agents", "View", "Misc"]
LATE_SECTIONS = ["No prefix", "In copy mode"]
COLORS = {  # 16-colour ANSI so it follows the terminal's theme
    "Tabs": "34", "Panes": "32", "Sessions": "35", "Copy": "33", "Agents": "36",
    "View": "94", "Misc": "37", "No prefix": "31", "In copy mode": "93",
}
EXTRA_COLORS = ["96", "95", "92", "91", "36", "35"]
NOUN_COLORS = [(r"panes?|splits?", "32"), (r"tabs?", "34"), (r"sessions?", "35"),
               (r"copy|paste", "33"), (r"agents?", "36")]
NOUN_RE = re.compile(r"\b(%s)\b" % "|".join("(%s)" % p for p, _ in NOUN_COLORS), re.I)


def humanize(title):
    """'Jump to Agent Needing Attention (popup)' -> 'jump to agent needing attention'."""
    title = re.sub(r"\s*\((popup)\)\s*$", "", title, flags=re.I)
    words = []
    for w in title.split(" "):
        bare = w.strip("()")
        if bare and bare[0].isupper() and bare[1:].islower() and bare not in KEEP_CAPS:
            w = w.replace(bare, bare.lower())
        words.append(w)
    out = " ".join(words)
    return out[:1].lower() + out[1:] if out[:1].isupper() and out[1:2].islower() \
        and words[0].strip("()") not in KEEP_CAPS else out


def pretty_name(action):
    """client.tab.move_to_new_window -> 'tab move to new window'."""
    parts = action.split(".")
    if parts[0] in ("client", "com"):
        parts = parts[1:]
    return " ".join(parts).replace("_", " ")


def read_notes(config_path):
    """{line number: note} from '-- cheat: ...' comments in init.lua."""
    notes = {}
    try:
        with open(config_path, encoding="utf-8") as f:
            for n, line in enumerate(f, 1):
                m = re.search(r"--\s*cheat:\s*(.*?)\s*$", line)
                if m:
                    notes[n] = m.group(1)
    except OSError:
        pass
    return notes


def parse_note(text):
    """'rare; Git: lazygit' -> {'rare': True, 'section': 'Git', 'desc': 'lazygit'}."""
    note = {}
    for part in (p.strip() for p in text.split(";")):
        low = part.lower()
        if low in ("rare", "everyday", "hide"):
            note[low] = True
            continue
        m = re.match(r"^([^:]{1,30}):\s*(.*)$", part)
        if m and m.group(1).strip():
            note["section"] = m.group(1).strip()
            part = m.group(2)
        if part:
            note["desc"] = part
    return note


# ── Building the rows ────────────────────────────────────────────────────────

class Row:
    def __init__(self, keys, desc, section, rare=False, order=0, prefix=None):
        self.keys = keys      # rex key names, already merged
        self.desc = desc
        self.section = section
        self.rare = rare
        self.order = order
        self.prefix = prefix  # the prefix key, for keys pressed after one


def load_keymap():
    out = subprocess.run([REX, "keymap", "--json"], stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, timeout=10)
    if out.returncode not in (0, 1) or not out.stdout.strip():
        raise RuntimeError((out.stderr or b"rex keymap failed").decode().strip())
    return json.loads(out.stdout)


_client_titles = None


def client_title(action):
    """The app's own title for one of its actions, fetched only when needed."""
    global _client_titles
    if _client_titles is None:
        _client_titles = {}
        try:
            clients = json.loads(subprocess.run(
                [REX, "client", "ls", "--json"], stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, timeout=5).stdout or b"{}")
            for c in clients.get("clients", []):
                if (c.get("info") or {}).get("kind") == "app":
                    acts = json.loads(subprocess.run(
                        [REX, "-C", c["client_id"], "actions", "--json"],
                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                        timeout=5).stdout or b"{}")
                    for a in acts.get("actions", []):
                        if a.get("title"):
                            _client_titles[a["name"]] = a["title"]
                    break
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
    title = _client_titles.get(action)
    return humanize(title) if title else None


def describe(action, args, lua):
    """(section, single description, grouped description, sort value, rare,
    the action that really runs)."""
    args = dict(args or {})
    info = lua.get(action)
    # A Lua action that runs another action, like tracked_switch, is described
    # as the action it runs.
    inner = args.get("action")
    if info and isinstance(inner, str) and (inner in ACTIONS or "." in inner):
        return describe(inner, {k: v for k, v in args.items() if k != "action"}, lua)
    if info:
        cat = (info.get("category") or "Misc").strip()
        section = LUA_SECTIONS.get(cat.lower(), cat)
        desc = humanize(info.get("title") or action.replace("_", " "))
        return section, desc, desc, sort_value(args), False, action
    section, template = ACTIONS.get(action) or (None, None)
    if template is None:
        section = {"pane": "Panes", "session": "Sessions"}.get(action.split(".")[0], "Misc")
        if action.startswith("client.tab."):
            section = "Tabs"
        template = client_title(action) or pretty_name(action)
    single = template
    grouped = template
    for field in ("direction", "index", "key"):
        token = "{%s}" % field
        if token in template:
            value = args.get(field, "")
            value = show_key(value) if field == "key" else str(value)
            single = single.replace(token, value)
            # direction and index merge rows; key keeps rows apart
            grouped = grouped.replace(token, "" if field != "key" else value)
    grouped = re.sub(r"\s+", " ", grouped).strip()
    return (section, single.strip(), grouped, sort_value(args), action in RARE_ACTIONS,
            action)


def sort_value(args):
    if "direction" in args:
        return DIRECTION_RANK.get(args["direction"], 9)
    if isinstance(args.get("index"), int):
        return args["index"]
    return 0


def build_rows(keymap):
    lua = {a["name"]: a for a in keymap.get("actions", []) if a.get("kind") == "lua"}
    notes = read_notes((keymap.get("config") or {}).get("path", ""))
    bindings = [b for b in keymap.get("bindings", []) if not b.get("mode")]
    prefixes = {}
    for b in bindings:
        if len(b["keys"]) > 1:
            prefixes[b["keys"][0]] = prefixes.get(b["keys"][0], 0) + 1
    main_prefix = max(prefixes, key=prefixes.get) if prefixes else None
    bound_direct = {normalize(b["keys"][0]) for b in bindings if len(b["keys"]) == 1}

    # One entry per binding, then merge those that differ only by direction/index.
    groups, seen = {}, set()
    for b in bindings:
        keys = b["keys"]
        if tuple(keys) in seen:  # lower in a key's stack: it never runs
            continue
        seen.add(tuple(keys))
        line = int((b.get("source") or ":0").rsplit(":", 1)[-1] or 0)
        note = parse_note(notes.get(line, ""))
        if note.get("hide"):
            continue
        if b["action"] == "client.key.forward" and not note.get("desc"):
            continue  # a Lua function binding; nothing to say without a note
        section, single, grouped, rank, rare, action = describe(
            b["action"], b.get("args"), lua)
        prefix = keys[0] if len(keys) > 1 else None
        if prefix is None:
            section = "No prefix"
        if note.get("section"):
            section = note["section"]
        if note.get("desc"):
            single = grouped = note["desc"]
        if note.get("rare"):
            rare = True
        if note.get("everyday"):
            rare = False
        last = keys[-1]
        sig = (section, prefix, frozenset(parse_key(last)[0]), action, grouped, rare,
               len(keys))
        g = groups.setdefault(sig, {"members": [], "line": line})
        g["members"].append((rank, line, last, single, action))
        g["line"] = min(g["line"], line)

    rows = []
    for (section, prefix, _, action, grouped, rare, _n), g in groups.items():
        members = sorted(g["members"])
        keys = [m[2] for m in members]
        desc = members[0][3] if len(members) == 1 else grouped
        row = Row(keys, desc, section, rare, g["line"], prefix)
        row.action = action if len(members) == 1 else None
        rows.append(row)
    rows = merge_pairs(rows)
    return rows, main_prefix, bound_direct


def merge_pairs(rows):
    """'( prev session' + ') next session' -> '( )  prev / next session'."""
    out, merged = [], set()
    for i, r in enumerate(rows):
        if i in merged:
            continue
        pair = PAIR_PART.get(getattr(r, "action", None))
        if not pair:
            out.append(r)
            continue
        actions, _, before, after = pair
        found = {}
        for j, s in enumerate(rows):
            a = getattr(s, "action", None)
            if j not in merged and a in actions and a not in found and \
                    s.section == r.section and s.prefix == r.prefix and s.rare == r.rare \
                    and same_mods(s.keys[0], r.keys[0]) and s.desc == ACTIONS[a][1]:
                found[a] = j
        if len(found) < 2:
            out.append(r)
            continue
        present = [a for a in actions if a in found]
        words = [PAIRS_WORDS[a] for a in present]
        keys = [rows[found[a]].keys[0] for a in present]
        merged.update(found.values())
        out.append(Row(keys, before + " / ".join(words) + after, r.section, r.rare,
                       min(rows[j].order for j in found.values()), r.prefix))
    return out


def same_mods(a, b):
    return parse_key(a)[0] == parse_key(b)[0]


def normalize(key):
    mods, name = parse_key(key)
    return (frozenset(mods), name)


def build_sections(show_all, keymap):
    rows, prefix, bound = build_rows(keymap)
    sections = {}
    for r in sorted(rows, key=lambda r: r.order):
        if show_all or not r.rare:
            sections.setdefault(r.section, []).append(r)

    copy_rows = [Row(k, d, "In copy mode") for k, d, everyday in COPY_MODE
                 if show_all or everyday]
    order = [s for s in SECTION_ORDER if s in sections]
    order += [s for s in sections if s not in SECTION_ORDER and s not in LATE_SECTIONS]
    order += [s for s in LATE_SECTIONS[:1] if s in sections]
    result = [(s, sections[s]) for s in order]
    result.append(("In copy mode", copy_rows))
    if show_all:
        for name, entries in BUILTIN:
            rows = []
            for keys, desc in entries:
                left = [k for k in keys if normalize(k) not in bound]
                if len(left) == len(keys):
                    rows.append(Row(keys, desc, name))
            if rows:
                result.append((name, rows))
    return result, prefix


def build_yazi_sections(show_all):
    result = []
    for name, entries in YAZI:
        rows = [Row(keys, desc, name) for keys, desc, everyday in entries
                if show_all or everyday]
        if rows:
            result.append((name, rows))
    return result, None


def page_sections(page, show_all, keymap):
    if page == "yazi":
        return build_yazi_sections(show_all)
    return build_sections(show_all, keymap)


# ── Layout ───────────────────────────────────────────────────────────────────

def color_for(section, extra={}):
    if section in COLORS:
        return COLORS[section]
    if section.startswith("Built-in"):
        return "90"
    if section not in extra:
        extra[section] = EXTRA_COLORS[len(extra) % len(EXTRA_COLORS)]
    return extra[section]


class Style:
    def __init__(self, color=True):
        self.color = color

    def __call__(self, text, code):
        if not self.color or not code:
            return text
        return "\033[%sm%s\033[0m" % (code, text)

    def desc(self, text):
        if not self.color:
            return text

        def paint(m):
            for (_, code), group in zip(NOUN_COLORS, m.groups()[1:]):
                if group:
                    return "\033[%sm%s\033[0m" % (code, m.group(0))
            return m.group(0)
        return NOUN_RE.sub(paint, text)


def key_cell(row, main_prefix):
    shown = show_keys(row.keys)
    if row.prefix and row.prefix != main_prefix:
        shown = show_key(row.prefix) + " " + shown
    return shown


def truncate(text, width):
    return text if len(text) <= width else text[:max(0, width - 1)] + "…"


def section_block(name, rows, key_w, col_w, style, main_prefix):
    """A section's lines as (visible width, text) pairs."""
    code = color_for(name)
    title = name.upper()
    rule = "─" * max(2, col_w - len(title) - 1)
    lines = [(col_w, style(title, code + ";1") + " " + style(rule, code + ";2"))]
    for r in rows:
        k = key_cell(r, main_prefix)
        d = truncate(r.desc, col_w - key_w - 2)
        text = " " * (key_w - len(k)) + style(k, code + ";1") + "  " + style.desc(d)
        lines.append((key_w + 2 + len(d), text))
    return lines


def plan(sections, ncols, main_prefix, max_col_w=None):
    """Split sections into ncols columns in order, balancing their heights."""
    heights = [len(rows) + 1 for _, rows in sections]
    n = len(sections)
    ncols = max(1, min(ncols, n))
    # Linear partition: minimise the tallest column (sections keep their order).
    best = {}

    def solve(i, k):
        if (i, k) in best:
            return best[(i, k)]
        if k == 1:
            res = (sum(heights[i:]) + (n - i - 1), [n])
        else:
            res = None
            total = -1
            for j in range(i + 1, n - k + 2):
                total += heights[j - 1] + 1
                rest = solve(j, k - 1)
                h = max(total, rest[0])
                if res is None or h < res[0]:
                    res = (h, [j] + rest[1])
        best[(i, k)] = res
        return res

    height, cuts = solve(0, ncols)
    columns, start = [], 0
    for end in cuts:
        columns.append(sections[start:end])
        start = end
    widths = []
    for col in columns:
        rows = [r for _, rs in col for r in rs]
        key_w = max([len(key_cell(r, main_prefix)) for r in rows] or [1])
        desc_w = max([len(r.desc) for r in rows] or [1])
        head_w = max([len(name) + 3 for name, _ in col] or [1])
        w = max(key_w + 2 + desc_w, head_w)
        if max_col_w:
            w = min(w, max_col_w)
        widths.append((key_w, w))
    gutter = 4
    width = sum(w for _, w in widths) + gutter * (len(columns) - 1)
    return {"columns": columns, "widths": widths, "height": height, "width": width,
            "gutter": gutter}


MARGIN_X, HEADER_ROWS = 2, 2  # left/right margin; title line + blank line


def choose(sections, main_prefix, avail_w, avail_h):
    """The layout that fits avail_w x avail_h with the best shape, else scrolls."""
    plans = [plan(sections, n, main_prefix) for n in range(1, 5)]
    plans = [p for i, p in enumerate(plans) if i == 0 or len(p["columns"]) == i + 1]
    content_w = avail_w - 2 * MARGIN_X
    content_h = avail_h - HEADER_ROWS - 1
    fits = [p for p in plans if p["width"] <= content_w and p["height"] <= content_h]
    if fits:
        # Cells are about twice as tall as wide; aim for a gently landscape box.
        return min(fits, key=lambda p: abs(p["width"] / (2.0 * max(1, p["height"])) - 1.4))
    wide = [p for p in plans if p["width"] <= content_w]
    if wide:
        return min(wide, key=lambda p: p["height"])
    p = plans[0]
    return plan(sections, 1, main_prefix, max_col_w=max(20, content_w))


def render(sections, main_prefix, show_all, width, height, style, page="rex"):
    p = choose(sections, main_prefix, width, height)
    columns = []
    for col, (key_w, col_w) in zip(p["columns"], p["widths"]):
        lines = []
        for i, (name, rows) in enumerate(col):
            if i:
                lines.append((0, ""))
            lines.extend(section_block(name, rows, key_w, col_w, style, main_prefix))
        columns.append((col_w, lines))
    body = []
    for i in range(p["height"]):
        parts = []
        for c, (col_w, lines) in enumerate(columns):
            vis, text = lines[i] if i < len(lines) else (0, "")
            pad = col_w - vis if c < len(columns) - 1 else 0
            parts.append(text + " " * pad + (" " * p["gutter"] if c < len(columns) - 1 else ""))
        body.append((" " * MARGIN_X + "".join(parts)).rstrip())
    inner_w = max(p["width"], 40)
    if page == "yazi":
        left = "YAZI"
        right = "y back to Rex · "
    else:
        left = "USING PREFIX " + (show_key(main_prefix) if main_prefix else "(none)")
        right = "y Yazi · "
    right += "m to show fewer" if show_all else "m to show all"
    gap = max(2, inner_w - len(left) - len(right))
    title = " " * MARGIN_X + style(left, "1") + " " * gap + style(right, "2;3")
    return [title, ""], body, inner_w + 2 * MARGIN_X


# ── The popup ────────────────────────────────────────────────────────────────

def rex_json(*args):
    out = subprocess.run([REX] + list(args), stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL, timeout=5)
    return json.loads(out.stdout) if out.returncode == 0 and out.stdout.strip() else None


def tiled_rects(node, out):
    """Collect (rect, block_id) for every block in a tiled layout."""
    if isinstance(node, dict):
        if node.get("block_id") and node.get("rect"):
            out.append((node["rect"], node["block_id"]))
        for child in node.values():
            tiled_rects(child, out)
    elif isinstance(node, list):
        for child in node:
            tiled_rects(child, out)
    return out


def find_layer():
    """(session_id, layer_id, bounds, window size in cells) for the floating
    layer showing this sheet. The window's size comes from its largest tiled
    pane, since a new popup may not have its real size yet."""
    block = os.environ.get("REX_BLOCK")
    if not block:
        return None
    try:
        view = rex_json("session", "inspect", block, "--json")
        for win in (view or {}).get("windows", []):
            mine = [l for l in win.get("layers", []) if l.get("kind") == "floating" and any(
                b.get("block_id") == block for b in l.get("blocks", []))]
            if not mine:
                continue
            rects = []
            for layer in win.get("layers", []):
                if layer.get("kind") == "tiled":
                    tiled_rects(layer.get("layout"), rects)
            window = None
            if rects:
                (_, _, w, h), biggest = max(rects, key=lambda r: r[0][2] * r[0][3])
                size = rex_json("block", "call", "-b", biggest, "size")
                if size and size.get("columns") and w and h:
                    window = (size["columns"] / w, (size["rows"] + CHROME_ROWS) / h)
            return view["session_id"], mine[0]["layer_id"], mine[0].get("bounds"), window
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        pass
    return None


CHROME_ROWS = 2  # rows a floating layer spends on its own frame


def fit_bounds(keymap, show_all, window, page="rex"):
    """[x, y, w, h] window fractions for a layer that just holds the sheet,
    centred, given the window's size in cells."""
    win_w, win_h = window
    sections, prefix = page_sections(page, show_all, keymap)
    head, body, width = render(sections, prefix, show_all, int(win_w * 0.94),
                               int(win_h * 0.92) - CHROME_ROWS, Style(False), page)
    rows = len(head) + len(body) + 1 + CHROME_ROWS
    w = min(0.96, (width + 2) / win_w)
    h = min(0.94, rows / win_h)
    return [round((1 - w) / 2, 4), round((1 - h) / 2, 4), round(w, 4), round(h, 4)]


class Popup:

    def __init__(self, keymap, fitted):
        self.keymap = keymap
        self.fitted = fitted  # opened at the right size already (--fitted)
        self.show_all = False
        self.page = "rex"  # or "yazi", switched with y
        self.scroll = 0
        self.style = Style(color=os.environ.get("NO_COLOR") is None)
        self.layer = None  # found on first use, by locate()
        self.window = None

    def sections(self):
        return page_sections(self.page, self.show_all, self.keymap)

    def locate(self):
        """Find this popup's layer and the window's size, once, when needed."""
        if self.layer is None:
            self.layer = find_layer() or False
            self.window = self.layer and self.layer[3]  # the window in cells
            if self.layer and not self.window and self.layer[2]:
                cols, rows = shutil.get_terminal_size()
                _, _, w, h = self.layer[2]
                self.window = (cols / w, (rows + CHROME_ROWS) / h)
        return self.layer and self.window

    def fit(self):
        """Resize the popup's layer around the sheet, centred in the window."""
        if not self.locate():
            return False
        bounds = fit_bounds(self.keymap, self.show_all, self.window, self.page)
        session_id, layer_id = self.layer[:2]
        subprocess.run([REX, "api", "call", "session.resize_layer", json.dumps(
            {"session_id": session_id, "layer_id": layer_id, "bounds": bounds})],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5)
        return True

    def draw(self):
        cols, rows = shutil.get_terminal_size()
        sections, prefix = self.sections()
        head, body, _ = render(sections, prefix, self.show_all, cols, rows, self.style,
                               self.page)
        view_h = max(1, rows - len(head))
        self.max_scroll = max(0, len(body) - view_h)
        self.scroll = max(0, min(self.scroll, self.max_scroll))
        shown = body[self.scroll:self.scroll + view_h]
        if self.max_scroll and self.scroll < self.max_scroll:
            shown[-1] = " " * MARGIN_X + self.style("↓ more (j/k, space)", "2;3")
        out = ["\033[H\033[2J"] + [line + "\r\n" for line in head + shown]
        sys.stdout.write("".join(out).rstrip("\r\n"))
        sys.stdout.flush()

    def run(self):
        import termios
        import tty
        fd = sys.stdin.fileno()
        saved = termios.tcgetattr(fd)
        wake_r, wake_w = os.pipe()
        signal.signal(signal.SIGWINCH, lambda *_: os.write(wake_w, b"x"))
        sys.stdout.write("\033[?1049h\033[?25l\033[?7l")  # alt screen, no cursor/wrap
        try:
            tty.setcbreak(fd)
            if not self.fitted and self.fit():
                select.select([wake_r], [], [], 0.25)  # let the resize land
            self.draw()
            while True:
                ready, _, _ = select.select([fd, wake_r], [], [])
                if wake_r in ready:
                    os.read(wake_r, 64)
                    self.draw()
                if fd not in ready:
                    continue
                key = os.read(fd, 32)
                if key in (b"m", b"M", b"y", b"Y"):
                    if key in (b"y", b"Y"):
                        self.page = "rex" if self.page == "yazi" else "yazi"
                    else:
                        self.show_all = not self.show_all
                    self.scroll = 0
                    if self.fit():
                        select.select([wake_r], [], [], 0.25)
                    self.draw()
                    continue
                step = {b"j": 1, b"\x1b[B": 1, b"\x0e": 1, b"k": -1, b"\x1b[A": -1,
                        b"\x10": -1, b" ": 10, b"\x1b[6~": 10, b"\x04": 10,
                        b"\x1b[5~": -10, b"\x15": -10, b"g": -10 ** 6, b"G": 10 ** 6}
                if key in step and self.max_scroll:
                    self.scroll += step[key]
                    self.draw()
                    continue
                break
        finally:
            sys.stdout.write("\033[?7h\033[?25h\033[?1049l")
            sys.stdout.flush()
            termios.tcsetattr(fd, termios.TCSADRAIN, saved)


def main(argv):
    args = list(argv)
    if "--print" in args:
        size = (120, 40)
        if "--size" in args:
            w, h = args[args.index("--size") + 1].split("x")
            size = (int(w), int(h))
        page = "yazi" if "--yazi" in args else "rex"
        sections, prefix = page_sections(page, "--all" in args,
                                         None if page == "yazi" else load_keymap())
        head, body, _ = render(sections, prefix, "--all" in args, size[0], size[1],
                               Style(color="--no-color" not in args), page)
        print("\n".join(head + body))
        return 0
    if "--bounds" in args:
        # Called by the Lua action before it opens the popup, so the popup
        # opens at its final size: prints the layer bounds as JSON.
        w, h = args[args.index("--bounds") + 1].split("x")
        print(json.dumps(fit_bounds(load_keymap(), False, (float(w), float(h)))))
        return 0
    try:
        keymap = load_keymap()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as e:
        print("cheat sheet: couldn't read the keymap: %s" % e, file=sys.stderr)
        return 1
    Popup(keymap, "--fitted" in args).run()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
