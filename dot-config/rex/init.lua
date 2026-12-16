-- Migrated from tmux, Ghostty and Alacritty.

-- tmux (~/.tmux.conf), prefix ctrl+b
rex.bind("ctrl+b>ctrl+b", "pane.send_key", { key = "ctrl+b" }) -- cheat: rare; send ⌃b to the program
rex.bind("ctrl+b>r", "client.config.reload")
rex.bind("ctrl+b>h", "pane.focus", { direction = "left" })
rex.bind("ctrl+b>k", "pane.focus", { direction = "up" })
rex.bind("ctrl+b>l", "pane.focus", { direction = "right" })
rex.bind("ctrl+b>j", "pane.focus", { direction = "down" })
rex.bind("ctrl+b>z", "pane.zoom")

-- ctrl+b { / } : like tmux swap-pane -U / -D. Swap the current pane with the
-- previous / next pane in the tab's tiled layout (wrapping); focus follows it.
local function tiled_order(session_id, block_id)
  local view = rex.session.view{ session_id = session_id }
  if not view then return nil end
  for _, win in ipairs(view.windows or {}) do
    for _, layer in ipairs(win.layers or {}) do
      if layer.kind == "tiled" then
        local order, found = {}, nil
        local function walk(node)
          if type(node) ~= "table" then return end
          if node.block_id then
            order[#order + 1] = node.block_id
            if node.block_id == block_id then found = #order end
          elseif node.split then
            walk(node.split.before)
            walk(node.split.after)
          end
        end
        walk(layer.layout)
        if found then return order, found end
      end
    end
  end
end

rex.action{
  name = "swap_pane",
  title = "Swap Pane with Previous/Next",
  category = "Pane",
  args = { offset = "integer" },
  run = function(ctx, args)
    if not (ctx.session_id and ctx.block_id) then return end
    local order, i = tiled_order(ctx.session_id, ctx.block_id)
    if not order or #order < 2 then return end
    local j = (i - 1 + args.offset) % #order + 1
    rex.session.swap_blocks{
      session_id = ctx.session_id,
      block_id = ctx.block_id,
      other_block_id = order[j],
    }
  end,
}
rex.bind("ctrl+b>shift+[", "swap_pane", { offset = -1 }) -- cheat: swap pane with previous ({)
rex.bind("ctrl+b>shift+]", "swap_pane", { offset = 1 })  -- cheat: swap pane with next (})
-- Close the pane, or the whole tab when it's the tab's last pane.
local function panes_in_tab(block_id)
  local view = rex.session.view{}
  if not view then return nil end
  for _, win in ipairs(view.windows or {}) do
    local count, found = 0, false
    for _, layer in ipairs(win.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        count = count + 1
        if b.block_id == block_id then found = true end
      end
    end
    if found then return count end
  end
end

rex.action{
  name = "close_pane_or_tab",
  title = "Close Pane (or Tab if Last)",
  category = "Pane",
  run = function(ctx)
    local n = ctx.block_id and panes_in_tab(ctx.block_id)
    if n == 1 then
      rex.client.queue("client.tab.close")
    else
      rex.client.queue("pane.close")
    end
  end,
}
rex.bind("ctrl+b>x", "close_pane_or_tab")

-- tmux windows -> Rex tabs (Rex counts tabs from 1)
rex.bind("ctrl+b>c", "client.tab.new")
rex.bind("ctrl+b>n", "client.tab.next")
rex.bind("ctrl+b>,", "client.tab.rename")
for i = 1, 9 do
  rex.bind("ctrl+b>" .. i, "client.tab.goto", { index = i })
end

-- tmux sessions
--
-- Rex has no "last session", so remember it ourselves. The app doesn't tell
-- the server which session it's showing; we only learn it from ctx.session_id
-- when one of our actions runs. Session-switching keys go through
-- "tracked_switch" so the session you leave is recorded before you leave it.
local cur_session, last_session

local function track(ctx)
  local sid = ctx.session_id
  if sid and sid ~= cur_session then
    last_session = cur_session
    cur_session = sid
  end
end

rex.action{
  name = "tracked_switch",
  title = "Switch Session (remembering this one)",
  category = "Session",
  args = { action = "string" },
  run = function(ctx, args)
    track(ctx)
    rex.client.queue(args.action)
  end,
}

rex.action{
  name = "last_session",
  title = "Go to Last Session",
  category = "Session",
  run = function(ctx)
    track(ctx)
    local target = last_session
    if not target or target == cur_session then return end
    if not rex.session.view{ session_id = target } then
      last_session = nil -- it was closed
      return
    end
    last_session, cur_session = cur_session, target
    rex.client.queue("session.select", { session_id = target })
  end,
}

rex.bind("ctrl+b>p", "last_session") -- cheat: last session
rex.bind("ctrl+b>s", "tracked_switch", { action = "session.switch" })
rex.bind("ctrl+b>shift+9", "tracked_switch", { action = "session.previous" }) -- (
rex.bind("ctrl+b>shift+0", "tracked_switch", { action = "session.next" })     -- )
rex.bind("cmd+k", "tracked_switch", { action = "session.switch" })
rex.bind("cmd+p", "tracked_switch", { action = "pane.go_to" })
rex.bind("shift+cmd+n", "tracked_switch", { action = "session.new" })
rex.bind("ctrl+b>shift+4", "session.rename")   -- $

-- ctrl+b b hides/shows the tab bar. The setting only cycles or takes a value,
-- so remember which way we last set it (assumes "shown" after a reload).
local tab_bar_hidden = false
rex.action{
  name = "toggle_tab_bar",
  title = "Hide or Show Tab Bar",
  category = "View",
  run = function()
    tab_bar_hidden = not tab_bar_hidden
    rex.client.queue("client.setting.interface.toolbar.auto_hide_toolbar",
      { value = tab_bar_hidden and "hidden" or "always_show" })
  end,
}
rex.bind("ctrl+b>b", "toggle_tab_bar") -- cheat: hide / show tab bar

-- Popups, like tmux display-popup: a floating pane in the current pane's
-- directory that closes when its program exits.
local function current_dir(ctx)
  if not ctx.block_id then return nil end
  local r = rex.block.call("com.superlogical.terminal", "pwd", { block_id = ctx.block_id })
  if not (r and r.pwd) then return nil end
  local path = r.pwd:gsub("^file://[^/]*", "")
  return (path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- Floating layers opened by the popup helpers below can be dismissed with
-- Escape. Track just those layers, so Escape keeps its normal meaning (and
-- reaches Claude, less, nvim, etc.) everywhere else.
local esc_popup_layers = {}

local function popup(ctx, command, bounds)
  local result = rex.session.new_layer{
    session_id = ctx.session_id,
    bounds = bounds or { 0.15, 0.15, 0.7, 0.7 },
    focus = true,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      options = { command = command, cwd = current_dir(ctx) },
    },
  }
  if result and result.layer_id then
    esc_popup_layers[result.layer_id] = true
  end
  return result
end

-- Close a tracked popup only when it has focus. Returning false lets Escape
-- pass through to the focused program in every other case.
rex.bind("escape", function(ctx)
  local session_id = ctx.session_id
  if not session_id then return false end

  local view = rex.session.view{ session_id = session_id }
  if not view then return false end

  local focused = ctx.block_id
  if not focused then
    for _, win in ipairs(view.windows or {}) do
      if win.window_id == view.active_window_id then
        focused = win.focused_block_id
        break
      end
    end
  end
  if not focused then return false end

  for _, win in ipairs(view.windows or {}) do
    for _, layer in ipairs(win.layers or {}) do
      local layer_id = layer.layer_id
      if layer.kind == "floating" and esc_popup_layers[layer_id] then
        for _, block in ipairs(layer.blocks or {}) do
          if block.block_id == focused then
            esc_popup_layers[layer_id] = nil
            rex.session.close_layer{ session_id = session_id, layer_id = layer_id }
            return true
          end
        end
      end
    end
  end
  return false
end)

rex.action{
  name = "claude_usage_popup",
  title = "Claude Code Usage (popup)",
  category = "Claude",
  run = function(ctx) return popup(ctx, { "claude", "/usage" }) end,
}
rex.bind("ctrl+b>u", "claude_usage_popup") -- cheat: Agents: Claude Code usage

rex.action{
  name = "pi_commit_popup",
  title = "Commit Staged Files with Pi (popup)",
  category = "Pi",
  run = function(ctx)
    return popup(ctx, { "pi", "/skill:commit-staged" })
  end,
}
rex.bind("ctrl+b>shift+s", "pi_commit_popup") -- cheat: Agents: commit staged files with pi

-- ctrl+b A : pick from the running agents (pi, claude, codex, ...) across all
-- sessions and jump to the one chosen. Rex has no built-in picker, so the list
-- opens in fzf in a popup, which calls agent_jump with the chosen pane.
local agent_names = { pi = true, claude = true, codex = true, gemini = true,
  opencode = true, aider = true, amp = true }

local function jump_to_block(session_id, block_id)
  pcall(rex.call, "session.attach", { session_id = session_id })
  pcall(rex.call, "session.focus_block", { session_id = session_id, block_id = block_id })
  rex.client.queue("session.select", { session_id = session_id })
end

rex.action{
  name = "agent_jump",
  title = "Jump to Agent Pane",
  category = "Agent",
  args = { session_id = "string", block_id = "string" },
  run = function(ctx, args)
    track(ctx)
    jump_to_block(args.session_id, args.block_id)
  end,
}

rex.action{
  name = "agents_popup",
  title = "Jump to Running Agent",
  category = "Agent",
  run = function(ctx)
    local items = {}
    -- Sort order: agents waiting for a response (blocked on a prompt, then
    -- done/error/idle), then working, then unknown. Within each state: the
    -- current session first, then sessions in list order; newest status first.
    local state_rank = { blocked = 0, done = 1, error = 1, idle = 1, working = 2, running = 3 }
    local sessions = (rex.call("session.list") or {}).sessions or {}
    for session_index, s in ipairs(sessions) do
      -- Lua calls only reach sessions this stream is attached to.
      pcall(rex.call, "session.attach", { session_id = s.session_id })
      local view = rex.session.view{ session_id = s.session_id }
      if view then
        for _, win in ipairs(view.windows or {}) do
          for _, layer in ipairs(win.layers or {}) do
            for _, block in ipairs(layer.blocks or {}) do
              if block.creator_name == "com.superlogical.terminal" then
                local status = rex.block.call("com.superlogical.terminal", "program_status",
                  { block_id = block.block_id, session_id = s.session_id })
                local records = (status and status.records) or {}
                local foreground_agent
                if #records == 0 then
                  local proc = rex.block.call("com.superlogical.terminal", "process",
                    { block_id = block.block_id, session_id = s.session_id })
                  local fg = proc and proc.foreground
                  local base = fg and (fg.argv0 or fg.name)
                  base = base and base:match("([^/]+)$")
                  if base and agent_names[base] then foreground_agent = base end
                end
                local to_add = {}
                if #records > 0 then
                  for _, rec in ipairs(records) do
                    table.insert(to_add, rec)
                  end
                elseif foreground_agent then
                  table.insert(to_add, { app = foreground_agent, state = "running" })
                end
                for _, rec in ipairs(to_add) do
                  local agent = rec.app or rec.effective_app or foreground_agent or "agent"
                  local state = rec.state or "running"
                  local proc = rex.block.call("com.superlogical.terminal", "process",
                    { block_id = block.block_id, session_id = s.session_id })
                  local cwd = (proc and proc.foreground and proc.foreground.cwd) or ""
                  local t = rex.block.call("com.superlogical.terminal", "title",
                    { block_id = block.block_id, session_id = s.session_id })
                  local title = ((t and t.title) or ""):gsub("%s+", " ")
                  table.insert(items, {
                    rank = state_rank[state] or 3,
                    session = (s.session_id == ctx.session_id) and 0 or session_index,
                    at = rec.updated_at or "",
                    line = string.format("%s\t%s\t%s%s | %s (%s) | %s | %s",
                      s.session_id, block.block_id, state == "blocked" and "! " or "  ",
                      s.label or s.session_id, agent, state, title, cwd),
                  })
                end
              end
            end
          end
        end
      end
    end

    rex.log("info", "agents_popup: found " .. #items .. " agents")
    if #items == 0 then
      rex.log("warn", "no running agents found")
      return
    end
    table.sort(items, function(a, b)
      if a.rank ~= b.rank then return a.rank < b.rank end
      if a.session ~= b.session then return a.session < b.session end
      return a.at > b.at
    end)

    -- Each line is "session<TAB>block<TAB>label"; fzf shows only the label.
    local script = [[
line=$(printf '%s\n' "$@" | fzf --delimiter='\t' --with-nth=3.. --prompt='agent> ' --reverse) || exit 0
IFS=$'\t' read -r sid bid _ <<< "$line"
rex do agent_jump session_id="$sid" block_id="$bid"
]]
    local command = { "/bin/bash", "-c", script, "agents" }
    for _, item in ipairs(items) do table.insert(command, item.line) end
    return popup(ctx, command)
  end,
}
rex.bind("ctrl+b>shift+a", "agents_popup") -- cheat: pick a running agent

-- ctrl+b a : jump to the agent that most recently stopped working (done or
-- waiting for input), across all sessions. Status records persist, so an agent
-- is skipped once visited until its status changes again; repeated presses
-- walk back through the remaining ones, newest first.
local agent_seen = {} -- block_id -> updated_at when we last visited it

rex.action{
  name = "next_attention_agent",
  title = "Jump to Agent Needing Attention",
  category = "Agent",
  run = function(ctx)
    track(ctx)
    local best
    local sessions = (rex.call("session.list") or {}).sessions or {}
    for _, s in ipairs(sessions) do
      pcall(rex.call, "session.attach", { session_id = s.session_id })
      local view = rex.session.view{ session_id = s.session_id }
      for _, win in ipairs((view and view.windows) or {}) do
        for _, layer in ipairs(win.layers or {}) do
          for _, block in ipairs(layer.blocks or {}) do
            if block.creator_name == "com.superlogical.terminal" then
              local status = rex.block.call("com.superlogical.terminal", "program_status",
                { block_id = block.block_id, session_id = s.session_id })
              for _, rec in ipairs((status and status.records) or {}) do
                local at = rec.updated_at or ""
                if block.block_id == ctx.block_id then
                  agent_seen[block.block_id] = at
                elseif rec.state ~= "working" and agent_seen[block.block_id] ~= at
                    and (not best or at > best.at) then
                  best = { session_id = s.session_id, block_id = block.block_id, at = at }
                end
              end
            end
          end
        end
      end
    end

    if not best then
      rex.log("info", "next_attention_agent: no agents need attention")
      return
    end
    agent_seen[best.block_id] = best.at
    jump_to_block(best.session_id, best.block_id)
  end,
}
rex.bind("ctrl+b>a", "next_attention_agent") -- cheat: next agent needing you

-- ctrl+b y : a popup numbers the code blocks and links on screen, newest
-- first. Press a digit to copy that code block or open that link in the
-- browser; any other key closes it. Actions run on this Mac even for remote
-- sessions, so pbcopy and open are local.
local copy_region = require("copy_region")
local TERMINAL = "com.superlogical.terminal"

-- The pane's text with soft wraps joined, reading at most the last 256 KiB.
-- format "vt" keeps colours as escape codes, one line per text line.
local function pane_text(block_id, format)
  local limit = 262144
  local r, err = rex.block.call(TERMINAL, "format",
    { block_id = block_id, format = format or "text", trim = true, unwrap = true, max_bytes = limit })
  if not (r and r.id) then return r and r.content, err end
  local parts, offset = {}, math.max(0, r.total - limit)
  while offset < r.total do
    local b, berr = rex.block.call(TERMINAL, "blob_read",
      { block_id = block_id, id = r.id, offset = offset, max_bytes = limit })
    if not (b and b.data and #b.data > 0) then return nil, berr or "empty blob_read" end
    parts[#parts + 1] = b.data
    offset = offset + #b.data
    if b.eof then break end
  end
  return table.concat(parts)
end

-- Run the first command that exists and succeeds (macOS first, then Linux).
local function run_first(commands, stdin)
  for _, argv in ipairs(commands) do
    local r = rex.exec(argv, { stdin = stdin, timeout = 5 })
    if r and r.ok then return true end
  end
  return false
end

local copy_choices = {} -- what the last ctrl+b y popup listed

-- Drop n leading columns (the shared indent) from a coloured line, keeping
-- the escape codes among them so the colours still apply.
local function strip_columns(line, n)
  local kept, i = {}, 1
  while n > 0 and i <= #line do
    local esc = line:match("^\27%[[%d;:?]*%a", i)
    if esc then kept[#kept + 1] = esc; i = i + #esc else n, i = n - 1, i + 1 end
  end
  return table.concat(kept) .. line:sub(i)
end

-- A code item's lines as shown in the pane, coloured when vt lines exist.
local function snippet(c, vt_lines, max)
  local out = {}
  for k = 0, math.min(c.count, max) - 1 do
    local line = vt_lines and vt_lines[#vt_lines - c.from_end + k]
    out[#out + 1] = line and strip_columns(line, c.indent)
      or (c.text:match("^" .. ("[^\n]*\n"):rep(k) .. "([^\n]*)") or "")
  end
  if c.count > max then out[#out + 1] = ("\27[2m… %d more lines\27[0m"):format(c.count - max) end
  return out
end

rex.action{
  name = "copy_region",
  title = "Copy Code Block or Open Link on Screen",
  category = "Pane",
  run = function(ctx)
    if not ctx.block_id then return end
    local text, err = pane_text(ctx.block_id)
    if not text then return rex.log("warn", "copy_region: " .. tostring(err)) end
    local size = rex.block.call(TERMINAL, "size", { block_id = ctx.block_id })
    copy_choices = { unpack(copy_region.parse(text, size and size.rows), 1, 9) }

    -- Each item is a numbered header; code shows its first lines underneath,
    -- indented and in the pane's colours.
    local vt_lines
    for _, c in ipairs(copy_choices) do
      if c.kind == "code" then
        local vt = pane_text(ctx.block_id, "vt")
        if vt then
          vt_lines = {}
          for line in (vt .. "\n"):gmatch("(.-)\r?\n") do vt_lines[#vt_lines + 1] = line end
        end
        break
      end
    end
    local menu = {}
    for i, c in ipairs(copy_choices) do
      local number = ("\27[1;33m%d\27[0m  "):format(i)
      if c.kind == "link" then
        menu[#menu + 1] = number .. "\27[4;34m" .. c.preview .. "\27[0m"
      else
        menu[#menu + 1] = number .. ("\27[2m%s, %d line%s\27[0m"):format(
          c.lang or "code", c.count, c.count == 1 and "" or "s")
        for _, line in ipairs(snippet(c, vt_lines, 8)) do
          menu[#menu + 1] = "   " .. line .. "\27[0m"
        end
        -- A gap after code; the footer already has one before it.
        if i < #copy_choices then menu[#menu + 1] = "" end
      end
    end
    if #menu == 0 then menu[1] = "No code blocks or links on screen." end

    -- Line wrap off (cut long lines). One keypress: a digit picks, any other
    -- key closes the popup.
    local script = [[
printf '\033[?7l'; printf '%s\n' "$@"; printf '\n\033[2m1-9 copy/open, other key closes\033[0m'
read -rsn1 k; case $k in [1-9]) rex do copy_region_pick n="$k" >/dev/null ;; esac
]]
    local height = math.min(0.9, (#menu + 4) / ((size and size.rows) or 40))
    return popup(ctx, { "/bin/bash", "-c", script, "copy_region", unpack(menu) },
      { 0.325, 0.2, 0.35, math.max(0.15, height) })
  end,
}

rex.action{
  name = "copy_region_pick",
  title = "Copy Code Block or Open Link (by number)",
  category = "Pane",
  args = { n = "integer" },
  run = function(_, args)
    local c = copy_choices[args.n]
    if not c then return end
    if c.kind == "link" then
      return { opened = run_first({ { "/usr/bin/open", c.text }, { "xdg-open", c.text } }) }
    end
    return { copied = run_first({ { "/usr/bin/pbcopy" }, { "wl-copy" },
      { "xclip", "-selection", "clipboard" } }, c.text) }
  end,
}
rex.bind("ctrl+b>y", "copy_region") -- cheat: Copy: copy code / open link on screen

-- ctrl+b [ : tmux-style copy mode, using Rex's built-in vim-style copy mode.
-- h/j/k/l move, / and ? search scrollback, v/V/C-v select, y yanks, Esc/q exits.
-- The nvim scrollback popup below remains available from the command palette.
-- A pane's rect in its window, as {x, y, w, h} fractions, from the tiled layout.
local function pane_rect(session_id, block_id)
  local view = rex.session.view{ session_id = session_id }
  if not view then return nil end
  local function find(node)
    if type(node) ~= "table" then return nil end
    if node.block_id == block_id and node.rect then return node.rect end
    for _, child in pairs(node) do
      local r = find(child)
      if r then return r end
    end
  end
  for _, win in ipairs(view.windows or {}) do
    for _, layer in ipairs(win.layers or {}) do
      if layer.kind == "tiled" then
        local r = find(layer.layout)
        if r then return r end
      end
    end
  end
end

rex.action{
  name = "scrollback_in_nvim",
  title = "Open Scrollback in Neovim (popup)",
  category = "Pane",
  run = function(ctx)
    if not ctx.block_id then return end
    -- Capture with colour codes (vt) and let scrollback.lua render them.
    -- Width: the source pane's width + 10% (room for line numbers), capped at
    -- the window, centred on the pane. Height stays at 90%.
    local x, w = 0.05, 0.9
    local rect = pane_rect(ctx.session_id, ctx.block_id)
    if rect then
      w = math.min(rect[3] * 1.1, 1)
      local centre = rect[1] + rect[3] / 2
      x = math.max(0, math.min(centre - w / 2, 1 - w))
    end
    local script = "export REX_SCROLLBACK_FILE=$(mktemp)"
      .. " && rex capture -b '" .. ctx.block_id .. "' --format vt --trim > \"$REX_SCROLLBACK_FILE\""
      .. " && nvim -c 'luafile ~/.config/rex/scrollback.lua'"
    return rex.session.new_layer{
      session_id = ctx.session_id,
      bounds = { x, 0.05, w, 0.9 },
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "zsh", "-c", script }, cwd = current_dir(ctx) },
      },
    }
  end,
}
rex.bind("ctrl+b>[", "pane.copy_mode.enter")

-- ctrl+b ? shows a cheat sheet of the bindings in this file, detected from
-- `rex keymap` (~/.config/rex/cheatsheet.py, like tmux-cheatsheet). The
-- script first works out the popup's size, so it opens already fitted to the
-- sheet. m shows the rarer keys, any other key closes.
-- Describe a key yourself by ending its rex.bind line with "-- cheat: ..."
-- (see the top of cheatsheet.py).
rex.action{
  name = "keybinds_popup",
  title = "Keybind Cheat Sheet (popup)",
  category = "Help",
  run = function(ctx)
    -- macOS's own python3 starts fastest; fall back to whatever is on PATH,
    -- and to the raw keymap if Python can't run at all.
    local script = [[
p=/usr/bin/python3; [ -x "$p" ] || p=python3
"$p" -S "$0" $1 || { rex keymap | less -R; }
]]
    local sheet = os.getenv("HOME") .. "/.config/rex/cheatsheet.py"
    local python = "/usr/bin/python3"

    -- The window's size in cells, from the focused pane's size and its share
    -- of the window (2 rows for the floating layer's frame, as the script
    -- assumes). Then ask the script where a layer that fits the sheet goes.
    local bounds, fitted = { 0.04, 0.04, 0.92, 0.92 }, false
    local size = ctx.block_id and rex.block.call(TERMINAL, "size", { block_id = ctx.block_id })
    local rect = ctx.block_id and pane_rect(ctx.session_id, ctx.block_id)
    if size and size.columns and rect and rect[3] > 0 and rect[4] > 0 then
      local window = string.format("%dx%d", math.floor(size.columns / rect[3]),
        math.floor((size.rows + 2) / rect[4]))
      local r = rex.exec({ python, "-S", sheet, "--bounds", window }, { timeout = 5 })
      local x, y, w, h = ((r and r.ok and r.stdout) or ""):match(
        "%[([%d.]+),%s*([%d.]+),%s*([%d.]+),%s*([%d.]+)%]")
      if x then
        bounds = { tonumber(x), tonumber(y), tonumber(w), tonumber(h) }
        fitted = true
      end
    end
    -- --fitted: the popup already has its size, so the script needn't resize it.
    return popup(ctx, { "/bin/sh", "-c", script, sheet, fitted and "--fitted" or "" }, bounds)
  end,
}
rex.bind("ctrl+b>shift+/", "keybinds_popup") -- cheat: this cheat sheet

-- ctrl+h/j/k/l move between panes, like vim-tmux-navigator: when the pane is
-- running (n)vim the key is passed through, and nvim moves between its own
-- splits, handing back to Rex at the edge (~/.config/nvim/after/plugin/rex_navigator.lua).
-- Elsewhere these keys no longer reach programs
-- (ctrl+h backspace, ctrl+l clear, ctrl+k kill-line, ctrl+j newline).
local function running_vim(block_id)
  local p = block_id and rex.block.call("com.superlogical.terminal", "process", { block_id = block_id })
  local fg = p and p.foreground
  if not fg then return false end
  for _, s in ipairs({ fg.name, fg.argv0, fg.invoked_path }) do
    local base = s and s:match("([^/]+)$")
    if base and (base == "nvim" or base == "vim" or base == "vi") then return true end
  end
  return false
end

-- Focus through the server, not a pane.focus client action: the latter needs
-- Remote Control and an unambiguous app client, which is a problem for Rex
-- sessions viewed from another machine.
local function focus_direction(ctx, direction)
  if not ctx.session_id then
    rex.client.queue("pane.focus", { direction = direction })
    return
  end
  if ctx.block_id then
    rex.session.focus_block{ session_id = ctx.session_id, block_id = ctx.block_id }
  end
  rex.session.focus_direction{
    session_id = ctx.session_id,
    direction = direction,
    wrap = false,
  }
end

rex.action{
  name = "navigate",
  title = "Navigate Pane (vim-aware)",
  category = "Pane",
  args = { key = "string", direction = "string" },
  run = function(ctx, args)
    if running_vim(ctx.block_id) then
      rex.client.queue("pane.send_key", { key = args.key })
    else
      focus_direction(ctx, args.direction)
    end
  end,
}
rex.bind("ctrl+h", "navigate", { key = "ctrl+h", direction = "left" })  -- cheat: move to pane / vim split
rex.bind("ctrl+j", "navigate", { key = "ctrl+j", direction = "down" })  -- cheat: move to pane / vim split
rex.bind("ctrl+k", "navigate", { key = "ctrl+k", direction = "up" })    -- cheat: move to pane / vim split
rex.bind("ctrl+l", "navigate", { key = "ctrl+l", direction = "right" }) -- cheat: move to pane / vim split
rex.bind("alt+shift+h", "pane.resize", { amount = 5, direction = "left" })
rex.bind("alt+shift+l", "pane.resize", { amount = 5, direction = "right" })
rex.bind("alt+shift+k", "pane.resize", { amount = 5, direction = "up" })
rex.bind("alt+shift+j", "pane.resize", { amount = 5, direction = "down" })
rex.bind("alt+j", "pane.split", { direction = "down" })
rex.bind("alt+k", "pane.split", { direction = "up" })
rex.bind("alt+l", "pane.split", { direction = "right" })
rex.bind("alt+shift+g", "pane.split", { direction = "right" })
rex.bind("alt+h", "pane.split", { direction = "left" })
rex.bind("alt+x", "pane.close")

-- Escape closes a pane whose own program is glow, such as the nvim <leader>mg
-- preview float (~/.config/nvim/after/plugin/rex_glow.lua). Glow started from
-- a shell isn't the pane's own program, so Escape reaches it as usual. Every
-- other pane gets Escape untouched: returning false passes the key on.
rex.bind("escape", function(ctx) -- cheat: close popup / glow preview
  if not ctx.block_id then return false end
  local p = rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id })
  local child = p and p.child
  local base = child and (child.name or child.argv0 or ""):match("([^/]+)$")
  if base ~= "glow" then return false end
  rex.call("block.close", { session_id = ctx.session_id, block_id = ctx.block_id })
  return true
end)

-- Ghostty (~/.config/ghostty/config)
rex.bind("ctrl+shift+cmd+j", "client.font.increase")
rex.bind("ctrl+shift+cmd+k", "client.font.decrease")

-- Alacritty (~/.config/alacritty/alacritty.toml)
rex.bind("alt+3", "pane.send_key", { key = "shift+3" }) -- cheat: rare; type #
rex.bind("alt+0", "client.font.increase")
rex.bind("alt+9", "client.font.decrease")
rex.bind("alt+8", "client.font.reset")
