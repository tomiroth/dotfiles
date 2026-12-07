-- Copy arbitrary text through Rex's OSC 52 clipboard forwarding.
local M = {}

local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

function M.base64_encode(data)
  local out = {}
  for i = 1, #data, 3 do
    local a, b, c = data:byte(i, i + 2)
    local n = a * 65536 + (b or 0) * 256 + (c or 0)
    local i1 = math.floor(n / 262144) % 64
    local i2 = math.floor(n / 4096) % 64
    local i3 = math.floor(n / 64) % 64
    local i4 = n % 64
    out[#out + 1] = alphabet:sub(i1 + 1, i1 + 1)
      .. alphabet:sub(i2 + 1, i2 + 1)
      .. (b and alphabet:sub(i3 + 1, i3 + 1) or "=")
      .. (c and alphabet:sub(i4 + 1, i4 + 1) or "=")
  end
  return table.concat(out)
end

local function command(text)
  return {
    "sh", "-c",
    "printf '\\033]52;c;%s\\a' \"$1\"",
    "rex-copy-region",
    M.base64_encode(text),
  }
end

-- A detached terminal runs without changing the source pane or its layout.
-- Its block closes automatically when printf exits.
function M.copy(session_id, text)
  if not session_id then return nil, "no session for clipboard helper" end
  local result, err = rex.session.new_block{
    session_id = session_id,
    flavor = "com.superlogical.terminal.shell",
    label = "copy-region-clipboard",
    options = { shell = "none", command = command(text) },
  }
  if not result or not result.block_id then
    return nil, err or "could not create clipboard helper"
  end
  return true, result.block_id
end

return M
