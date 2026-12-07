-- Run: luajit ~/.config/rex/copy_region_test.lua
local dir = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
package.path = dir .. "?.lua;" .. package.path
local parse = require("copy_region").parse

local failures, total = 0, 0
local function test(name, text, max_lines, want)
  total = total + 1
  local got = {}
  for _, c in ipairs(parse(text, max_lines)) do got[#got + 1] = c.kind .. ":" .. c.text end
  got, want = table.concat(got, " | "), table.concat(want, " | ")
  if got == want then
    print("ok - " .. name)
  else
    failures = failures + 1
    print(("FAIL - %s\n  want: %s\n  got:  %s"):format(name, want, got))
  end
end

test("code body without fences, newest first",
  "a https://one.io\n```lua\nlocal x = 1\n\n  print(x)\n```\n", nil,
  { "code:local x = 1\n\n  print(x)", "link:https://one.io" })
test("closing fence above the visible area is not an opening one",
  "```\nold\n```\ntext\n```sh\nls\n```", 4, { "code:ls" })
test("block partly visible still counts", "```\na\nb\n```\nz", 2, { "code:a\nb" })
test("unclosed and empty fences are ignored", "```\n```\n```py\nx = 1", nil, {})
test("links inside code are not separate items", "```\ncurl https://a.io\n```", nil,
  { "code:curl https://a.io" })
test("sentence punctuation and unbalanced brackets are trimmed",
  "(see https://a.io/x_(y)). <https://b.io/p?q=1>, 'https://c.io'!", nil,
  { "link:https://c.io", "link:https://b.io/p?q=1", "link:https://a.io/x_(y)" })
test("markdown link with URL text gives one item",
  "[https://a.io](https://a.io) and [t](http://b.io/c).", nil,
  { "link:http://b.io/c", "link:https://a.io" })
test("repeats keep the newest", "https://a.io\nhttps://b.io\nhttps://a.io", nil,
  { "link:https://a.io", "link:https://b.io" })
test("only the last max_lines lines", "https://old.io\nx\nhttps://new.io", 2,
  { "link:https://new.io" })
test("shared indent is removed, as pi renders code",
  " ```sh\n   cd ~/x\n     ls -la\n\n   echo\n ```", nil,
  { "code:cd ~/x\n  ls -la\n\necho" })
do
  total = total + 1
  local c = parse("x\n ```sh\n   a\n     b\n ```\ny")[1]
  local ok = c.from_end == 3 and c.count == 2 and c.indent == 3
  if not ok then failures = failures + 1 end
  print((ok and "ok" or "FAIL") .. " - code items locate their lines from the end")
end
test("screen starting inside a block: its closing fence opens nothing",
  "   tail of an earlier block\n ```\n Prose.\n ```sh\n   echo hi\n ```", nil,
  { "code:echo hi" })
test("a block still being written at the bottom is skipped",
  "```\ndone\n```\n```lua\nlocal half =", nil, { "code:done" })
test("bare scheme is not a link", "http:// nothing", nil, {})

print(("%d tests, %d failures"):format(total, failures))
os.exit(failures == 0 and 0 or 1)
