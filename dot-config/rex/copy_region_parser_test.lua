local source = debug.getinfo(1, "S").source:sub(2)
local directory = source:match("(.*/)") or "./"
package.path = directory .. "?.lua;" .. package.path

local parser = require("copy_region_parser")
local clipboard = require("copy_region_clipboard")
local tests = {}

local function test(name, fn)
  tests[#tests + 1] = { name = name, fn = fn }
end

local function eq(actual, expected, label)
  if actual ~= expected then
    error(string.format("%s\nexpected: %q\nactual:   %q",
      label or "values differ", tostring(expected), tostring(actual)), 2)
  end
end

local function count(actual, expected)
  eq(#actual, expected, "candidate count")
end

test("visible crop uses the last terminal rows", function()
  local rows = parser.visible_rows("one\ntwo\nthree\n", 2)
  eq(table.concat(rows, "|"), "two|three")
end)

test("visible crop preserves trailing blank rows", function()
  local rows = parser.visible_rows("one\ntwo\n\n\n", 3)
  eq(#rows, 3)
  eq(table.concat(rows, "|"), "two||")
end)

test("code body excludes fences and preserves content", function()
  local found = parser.parse("before\n```lua\nlocal x = 1\n\n  print(x)\n```\nafter\n", 7)
  count(found, 1)
  eq(found[1].kind, "code")
  eq(found[1].language, "lua")
  eq(found[1].text, "local x = 1\n\n  print(x)")
  eq(found[1].preview, "local x = 1")
  eq(found[1].row, 1)
end)

test("multiple code blocks retain reading order", function()
  local found = parser.parse("```sh\necho one\n```\n```\ntwo\n```\n", 6)
  count(found, 2)
  eq(found[1].text, "echo one")
  eq(found[2].text, "two")
end)

test("empty and incomplete code blocks are ignored", function()
  local found = parser.parse("```\n```\n```lua\nnever closed\n", 4)
  count(found, 0)
end)

test("bare and Markdown links copy clean destinations", function()
  local found = parser.parse(
    "See https://example.com/a, and [docs](https://example.com/d).\n", 1)
  count(found, 2)
  eq(found[1].text, "https://example.com/a")
  eq(found[2].text, "https://example.com/d")
end)

test("multiple links are ordered from left to right", function()
  local found = parser.parse("https://a.test x https://b.test y https://a.test\n", 1)
  count(found, 3)
  eq(found[1].text, "https://a.test")
  eq(found[2].text, "https://b.test")
  eq(found[3].text, "https://a.test")
  assert(found[1].col < found[2].col and found[2].col < found[3].col)
end)

test("balanced URL parentheses survive unmatched punctuation trimming", function()
  local found = parser.parse("https://en.wikipedia.org/wiki/Function_(mathematics)).\n", 1)
  count(found, 1)
  eq(found[1].text, "https://en.wikipedia.org/wiki/Function_(mathematics)")
end)

test("links inside complete fences are not duplicate candidates", function()
  local found = parser.parse("```md\nhttps://inside.test\n```\nhttps://outside.test\n", 4)
  count(found, 2)
  eq(found[1].kind, "code")
  eq(found[2].kind, "link")
  eq(found[2].text, "https://outside.test")
end)

test("UTF-8 before a link does not disturb its byte column", function()
  local found = parser.parse("π https://example.test\n", 1)
  count(found, 1)
  eq(found[1].col, 3)
end)

test("a full-width soft-wrapped URL is rejoined", function()
  local found = parser.parse("https://123456789012\npath/to?x=1 rest\n", 2, 20)
  count(found, 1)
  eq(found[1].text, "https://123456789012path/to?x=1")
end)

test("short rows do not absorb the next row into a URL", function()
  local found = parser.parse("https://a.test\nnext\n", 2, 80)
  count(found, 1)
  eq(found[1].text, "https://a.test")
end)

test("soft-wrapped code retains displayed row breaks", function()
  local found = parser.parse("```\nabcdefgh\nijkl\n```\n", 4, 8)
  count(found, 1)
  eq(found[1].text, "abcdefgh\nijkl")
end)

test("base64 RFC vectors", function()
  local vectors = {
    [""] = "", f = "Zg==", fo = "Zm8=", foo = "Zm9v",
    foob = "Zm9vYg==", fooba = "Zm9vYmE=", foobar = "Zm9vYmFy",
  }
  for plain, encoded in pairs(vectors) do
    eq(clipboard.base64_encode(plain), encoded, plain)
  end
end)

test("base64 handles UTF-8, NUL, and newlines", function()
  eq(clipboard.base64_encode("😀"), "8J+YgA==")
  eq(clipboard.base64_encode("a\0b"), "YQBi")
  eq(clipboard.base64_encode("a\nb"), "YQpi")
end)

local failures = 0
for _, case in ipairs(tests) do
  local ok, err = xpcall(case.fn, debug.traceback)
  if ok then
    io.write("ok - ", case.name, "\n")
  else
    failures = failures + 1
    io.stderr:write("not ok - ", case.name, "\n", err, "\n")
  end
end
io.write(string.format("%d tests, %d failures\n", #tests, failures))
if failures > 0 then os.exit(1) end
