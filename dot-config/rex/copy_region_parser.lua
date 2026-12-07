-- Find copyable code blocks and links in a terminal's visible text.
-- This module deliberately has no Rex or Neovim dependencies.
local M = {}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function preview(s)
  s = trim(s):gsub("%s+", " ")
  if #s <= 160 then return s end
  -- Do not cut a UTF-8 continuation byte in half.
  local last = 157 -- leave room for the UTF-8 ellipsis
  while last > 0 do
    local b = s:byte(last + 1)
    if not b or b < 0x80 or b >= 0xc0 then break end
    last = last - 1
  end
  return s:sub(1, last) .. "…"
end

-- Split without inventing an extra row after the capture's final newline.
-- Blank rows, including trailing blank rows, are retained.
function M.split_rows(text)
  local rows = {}
  local start = 1
  while start <= #text do
    local nl = text:find("\n", start, true)
    local row
    if nl then
      row = text:sub(start, nl - 1)
      start = nl + 1
    else
      row = text:sub(start)
      start = #text + 1
    end
    rows[#rows + 1] = row:gsub("\r$", "")
  end
  if #rows == 0 then rows[1] = "" end
  return rows
end

function M.visible_rows(text, height)
  local rows = M.split_rows(text)
  height = math.floor(tonumber(height) or #rows)
  if height < 1 then return { "" } end
  local first = math.max(1, #rows - height + 1)
  local visible = {}
  for i = first, #rows do visible[#visible + 1] = rows[i] end
  return visible
end

local function clean_url(url)
  -- Sentence punctuation is not part of a URL unless it occurs earlier.
  url = url:gsub("[%.,%!%?%;%:`]+$", "")
  local pairs_to_check = { { "(", ")" }, { "[", "]" }, { "{", "}" } }
  for _, pair in ipairs(pairs_to_check) do
    local open, close = pair[1], pair[2]
    while url:sub(-1) == close do
      local opens, closes = 0, 0
      for i = 1, #url do
        local ch = url:sub(i, i)
        if ch == open then opens = opens + 1 end
        if ch == close then closes = closes + 1 end
      end
      if closes <= opens then break end
      url = url:sub(1, -2)
    end
  end
  if url == "http://" or url == "https://" then return nil end
  return url
end

local function overlaps(ranges, start_col)
  for _, range in ipairs(ranges) do
    if start_col >= range[1] and start_col <= range[2] then return true end
  end
  return false
end

local function continuation(row)
  return row:match("^[^%s<>\"']+")
end

local function find_links(lines, code_rows, columns)
  local links = {}
  local skip_prefix = {}

  for row_number, line in ipairs(lines) do
    if not code_rows[row_number] then
      local first_col = (skip_prefix[row_number] or 0) + 1
      local markdown = {}
      local search_from = first_col

      -- Recognise Markdown destinations first so the bare-URL scanner can
      -- suppress the duplicate inside each Markdown range.
      while true do
        local s, e, url = line:find("%[[^%]]-%]%((https?://[^%s)]-)%)", search_from)
        if not s then break end
        links[#links + 1] = {
          kind = "link", text = url, preview = preview(url),
          row = row_number - 1, col = s - 1,
        }
        markdown[#markdown + 1] = { s, e }
        search_from = e + 1
      end

      search_from = first_col
      while true do
        local s, e = line:find("https?://[^%s<>\"']+", search_from)
        if not s then break end
        if not overlaps(markdown, s) then
          local url = line:sub(s, e)
          local end_row = row_number

          -- trim=false captures make a completely full row with a URL at its
          -- right edge a useful soft-wrap signal. Only that case is joined;
          -- ordinary short rows never absorb text from the following row.
          while e == #lines[end_row]
              and columns and columns > 0 and #lines[end_row] >= columns
              and lines[end_row]:match("%S$")
              and end_row < #lines and not code_rows[end_row + 1] do
            local next_row = lines[end_row + 1]
            local part = continuation(next_row)
            if not part then break end
            url = url .. part
            skip_prefix[end_row + 1] = math.max(skip_prefix[end_row + 1] or 0, #part)
            end_row = end_row + 1
            e = #part
          end

          url = clean_url(url)
          if url then
            links[#links + 1] = {
              kind = "link", text = url, preview = preview(url),
              row = row_number - 1, col = s - 1,
            }
          end
        end
        search_from = e + 1
      end
    end
  end
  return links
end

function M.parse(text, height, columns)
  local lines = M.visible_rows(text, height)
  local candidates = {}
  local code_rows = {}
  local row = 1

  while row <= #lines do
    local line = lines[row]
    local info = line:match("^%s*```([^`]*)$")
    if info then
      local close = row + 1
      while close <= #lines and not lines[close]:match("^%s*```%s*$") do
        close = close + 1
      end
      if close <= #lines then
        local body = {}
        for i = row, close do code_rows[i] = true end
        for i = row + 1, close - 1 do body[#body + 1] = lines[i] end
        local text_body = table.concat(body, "\n")
        if text_body:find("%S") then
          local language = info:match("^%s*([^%s]+)")
          local first = ""
          for _, body_row in ipairs(body) do
            if body_row:find("%S") then
              first = body_row
              break
            end
          end
          candidates[#candidates + 1] = {
            kind = "code", text = text_body, language = language,
            preview = preview(first), row = row - 1,
            col = (line:find("```", 1, true) or 1) - 1,
          }
        end
        row = close + 1
      else
        row = row + 1
      end
    else
      row = row + 1
    end
  end

  for _, link in ipairs(find_links(lines, code_rows, columns)) do
    candidates[#candidates + 1] = link
  end
  table.sort(candidates, function(a, b)
    if a.row ~= b.row then return a.row < b.row end
    return a.col < b.col
  end)
  return candidates, lines
end

return M
