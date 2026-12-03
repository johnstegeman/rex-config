-- The project's name, which is the one answer detection keeps from the old
-- implementation: it comes from git's common directory, so a worktree is named
-- after its repository and not after its branch, and a wrapper is named after
-- the wrapper. project_for answers the fields the shape decides; the name stays
-- this function's, and a pure function is checked here without a driver at all.

-- Resolve init.lua relative to this file so the test runs from any cwd.
local here = (arg and arg[0] or ""):match("^(.*)/") or "."
local M = dofile(here .. "/../init.lua")
local fails = 0
local count = 0

-- Render a value for a failure message: strings are quoted (so element
-- boundaries and embedded whitespace are visible), and a table's keys as well as
-- its elements, so a map that lost a field names what it lost.
local function show(value)
  if value == nil then return "<nil>" end
  if type(value) == "table" then
    local parts = {}
    for i = 1, #value do parts[i] = show(value[i]) end
    local keys = {}
    for key in pairs(value) do
      if type(key) ~= "number" then keys[#keys + 1] = key end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, key in ipairs(keys) do
      parts[#parts + 1] = tostring(key) .. " = " .. show(value[key])
    end
    return "{" .. table.concat(parts, ", ") .. "}"
  end
  if type(value) == "string" then return string.format("%q", value) end
  return tostring(value)
end

-- Whether two values are the same. Tables are compared key by key, not just
-- element by element, as in the other files: a map table carries no array part,
-- so looking only at its elements compares every two maps equal.
local function same(got, want)
  if type(got) ~= type(want) then return false end
  if type(want) ~= "table" then return got == want end
  if #got ~= #want then return false end
  for i = 1, #want do
    if not same(got[i], want[i]) then return false end
  end
  for key, value in pairs(want) do
    if not same(got[key], value) then return false end
  end
  for key in pairs(got) do
    if want[key] == nil then return false end
  end
  return true
end

local function eq(name, got, want)
  count = count + 1
  if not same(got, want) then
    fails = fails + 1
    io.stderr:write("FAIL " .. name .. "\n  got:  " .. show(got) .. "\n  want: " .. show(want) .. "\n")
  end
end

-- The guard on the guard, as in the other files: a map table whose value
-- changed, and one that lost its only key, each have to compare unequal, so the
-- comparison here cannot quietly go back to element lists.
local function not_eq(name, got, want)
  count = count + 1
  if same(got, want) then
    fails = fails + 1
    io.stderr:write("FAIL " .. name .. "\n  got and want compared equal: " .. show(got) .. "\n")
  end
end

not_eq("a map whose value changed does not compare equal",
  { type = "string" }, { type = "boolean" })
not_eq("a map that lost its key does not compare equal", {}, { type = "boolean" })

-- The common directory is the same file from every worktree of a repository --
-- `<wrapper>/.git` -- which is why the name it yields is the project's and not
-- the directory the flow was started in: probed inside a worktree, git still
-- answers the wrapper's own common directory.
eq("a common dir names its repository", M.project_from_common_dir("/w/repo/.git"),
  { root = "/w/repo", name = "repo" })
eq("another repository is named after itself", M.project_from_common_dir("/w/foo/.git"),
  { root = "/w/foo", name = "foo" })

if fails > 0 then os.exit(1) end
print("ok " .. count .. " assertions")
