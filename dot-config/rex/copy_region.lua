-- Find fenced code blocks and links in terminal text for init.lua's ctrl+b y.
-- Plain Lua with no Rex API, so copy_region_test.lua runs it under luajit.
local M = {}

local function count(s, pattern) return select(2, s:gsub(pattern, "")) end

-- Drop trailing punctuation and unbalanced closing brackets, so
-- "(see https://x.io/a_(b))." gives "https://x.io/a_(b)".
local opener = { [")"] = "%(", ["]"] = "%[", ["}"] = "{" }
local function clean_url(url)
  while true do
    local last = url:sub(-1)
    local open = opener[last]
    if last:match("[%.,;:!?'\"*]") or (open and count(url, "%" .. last) > count(url, open)) then
      url = url:sub(1, -2)
    else
      return url
    end
  end
end

-- One line, at most 100 bytes, without splitting a UTF-8 character.
local function preview(s)
  s = s:gsub("%s+", " "):gsub("^ ", "")
  if #s <= 100 then return s end
  return s:sub(1, 99):gsub("[\192-\255][\128-\191]*$", "") .. "…"
end

-- Remove the indent all non-blank lines share. Pi indents code blocks by
-- its margin plus two spaces, which shouldn't end up in the clipboard.
local function dedent(lines, from, to)
  local indent = math.huge
  for k = from, to do
    local lead = lines[k]:match("^(%s*)%S")
    if lead then indent = math.min(indent, #lead) end
  end
  local out = {}
  for k = from, to do out[#out + 1] = lines[k]:sub(indent + 1) end
  return table.concat(out, "\n"), indent
end

-- text: the pane's unwrapped text. max_lines: how many of its last lines
-- count as visible. Returns { kind = "code"|"link", text, preview, lang? }
-- items, bottom of the screen first, without repeats. A code item also has
-- from_end (its first body line, counted up from the last line of text,
-- 0 = last), count (body lines) and indent (removed), so a coloured capture
-- of the same pane can show the same lines.
--
-- Fences are paired from the bottom up. The top of a screen often starts
-- inside a code block, so its closing fence would look like an opening one,
-- but the newest output at the bottom is complete. Looking for a closing
-- fence, a fence with a language (```sh) is a block still being written and
-- is skipped.
function M.parse(text, max_lines)
  local lines = {}
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
  local first = #lines - (max_lines or #lines) + 1

  local code_at, in_code, close = {}, {}, nil -- code_at[open line] = item
  for i = #lines, 1, -1 do
    local lang = lines[i]:match("^%s*```%s*([%w_+.#-]*)%s*$")
    if lang and not close then
      if lang == "" then close = i end
    elseif lang then
      for k = i, close do in_code[k] = true end
      local body, indent = dedent(lines, i + 1, close - 1)
      if close >= first and body:find("%S") then
        code_at[i] = { kind = "code", text = body, preview = preview(body),
          lang = lang ~= "" and lang or nil, indent = indent,
          from_end = #lines - (i + 1), count = close - i - 1 }
      end
      close = nil
    end
  end

  local out, seen = {}, {}
  local function add(item)
    if not seen[item.text] then seen[item.text] = true; out[#out + 1] = item end
  end
  for i = #lines, math.max(first, 1), -1 do
    if code_at[i] then add(code_at[i]) end
    if not in_code[i] then
      local urls = {}
      for url in lines[i]:gmatch("https?://[^%s<>\"'`%[%]]+") do
        url = clean_url(url)
        if not url:match("^https?://$") then table.insert(urls, 1, url) end
      end
      for _, url in ipairs(urls) do add{ kind = "link", text = url, preview = preview(url) } end
    end
  end
  -- A block that opens above the visible lines but ends inside them.
  for i = first - 1, 1, -1 do if code_at[i] then add(code_at[i]) end end
  return out
end

return M
