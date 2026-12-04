-- Resolve init.lua relative to this file so the test runs from any cwd.
local here = (arg and arg[0] or ""):match("^(.*)/") or "."
local M = dofile(here .. "/../init.lua")
local fails = 0
local count = 0

-- Render a value for a failure message: strings are quoted (so element
-- boundaries and embedded whitespace are visible), tables element by element.
local function show(value)
  if value == nil then return "<nil>" end
  if type(value) == "table" then
    local parts = {}
    for i = 1, #value do parts[i] = show(value[i]) end
    return "{" .. table.concat(parts, ", ") .. "}"
  end
  if type(value) == "string" then return string.format("%q", value) end
  return tostring(value)
end

-- Whether two values are the same. Tables are compared key by key, not just
-- element by element, as in the other two files: a map table carries no array
-- part, so looking only at its elements compares every two maps equal.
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

-- The guard on the guard, as in the other two files: a map table whose value
-- changed, and one that lost its only key, each have to compare unequal, so the
-- comparison cannot quietly go back to element lists.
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

-- git's own listing, as `git worktree list --porcelain` prints it: records are
-- separated by a blank line, and the primary checkout of a repository is the
-- first record. Nothing here runs git -- every case is text in, table out, so
-- the parser is read against the format itself rather than against a machine.
eq("parse: a bare primary is flagged",
  M.parse_worktrees("worktree /w/repo\nbare\n\nworktree /w/repo/main\nbranch refs/heads/main\n")[1].bare, true)
eq("parse: a working tree is not bare",
  M.parse_worktrees("worktree /w/repo/main\nHEAD abc\n")[1].bare, false)

-- The branch a checkout is on is half of the name it answers to: a worktree at
-- ../feat-x on feat/x is a name and a directory, and a collision has to be able
-- to say both. A detached record -- a jj workspace is one -- names none.
local branchy = M.parse_worktrees("worktree /w/repo/feat-x\nHEAD abc\nbranch refs/heads/feat/x\n\n"
  .. "worktree /w/repo/other\nHEAD def\ndetached\n")
eq("parse: a record names the branch it is on", branchy[1].branch, "feat/x")
eq("parse: a detached record names no branch", branchy[2].branch, nil)
eq("parse: a bare record names no branch",
  M.parse_worktrees("worktree /w/repo\nbare\n")[1].branch, nil)

-- git prints LF wherever this flow runs, but a listing that went through an
-- editor or a wrapper that rewrote line endings arrives with CRLF, and a path
-- with a stray carriage return in it names no directory.
local crlf = M.parse_worktrees("worktree /w/repo\r\nbare\r\n\r\nworktree /w/repo/main\r\n")
eq("parse: a carriage return is not part of a path", crlf[1].path, "/w/repo")
eq("parse: a bare record survives CRLF", crlf[1].bare, true)
eq("parse: a CRLF listing is still two records", #crlf, 2)

-- The parser terminates the text it was handed, so a listing that stops mid
-- record still yields that record instead of dropping the newest worktree.
eq("parse: a last record without a newline is still a record", #M.parse_worktrees("worktree /w/repo"), 1)

-- The wrapper layout: a bare primary holding nothing but .git, the worktrees
-- beside a checkout named main. The primary is the first record, so the base is
-- /w/repo and not the /w/repo/main a name would suggest.
local wrapper = { { path = "/w/repo", bare = true }, { path = "/w/repo/feat-826" }, { path = "/w/repo/main" } }
eq("base: the primary checkout, not <root>/main", M.base_dir(wrapper, "/w/repo/feat-826"), "/w/repo")
eq("main: a bare base maps to <base>/main", M.main_dir(wrapper, "/w/repo"), "/w/repo/main")
eq("workspace: sibling of the main checkout", M.workspace_dir("/w/repo/main", "feat/x"), "/w/repo/feat-x")

-- A main with no directory to sit beside names no new directory at all: a
-- made-up "../<name>" would hand the create step a path nobody chose.
eq("workspace: an empty main names no directory", M.workspace_dir("", "feat/x"), nil)
eq("workspace: a trailing slash names no parent", M.workspace_dir("/w/foo/", "feat/x"), nil)
eq("workspace: no main at all names no directory", M.workspace_dir(nil, "feat/x"), nil)

-- A wrapper whose primary checkout is the wrapper itself is its own base: the
-- listing's first record IS the directory it was probed at, and the records under
-- it are the checkouts it holds rather than siblings of the directory they hang
-- off. The bare root the recipes build now is the other case, asserted above;
-- this one is still the answer for a wrapper built by the older recipes, where
-- the root was a checkout and main sat below it, so the rule has to keep it.
local colocated = { { path = "/w/repo" }, { path = "/w/repo/main" } }
eq("base: a wrapper probed at its own root is its own base", M.base_dir(colocated, "/w/repo"), "/w/repo")
-- ... and its main is still the checkout BESIDE it, not the root: a working-tree
-- base would otherwise name itself, and then a new directory would be the
-- wrapper's sibling instead of one of the checkouts it holds. The listing names
-- <base>/main, and that is the checkout the flow works in.
eq("main: the colocated wrapper's main is the workspace beside it", M.main_dir(colocated, "/w/repo"), "/w/repo/main")
-- No workspace_dir assertion here: it was the same call the bare-wrapper block
-- above already makes -- workspace_dir takes only (main, name), so the same two
-- arguments cannot say anything about the listing. The wrapper property this
-- block is about is main's, and that is the assertion above.

-- A repository that is just a repository has neither a wrapper nor a main
-- checkout to name, so it is its own base and its own main.
local plain = { { path = "/w/foo" } }
eq("base: a plain repo is its own base", M.base_dir(plain, "/w/foo"), "/w/foo")
eq("main: a working-tree base is itself", M.main_dir(plain, "/w/foo"), "/w/foo")
eq("workspace: a plain repo's sibling", M.workspace_dir("/w/foo", "feat/826"), "/w/feat-826")

-- A plain repository that happens to hold a checkout called main -- a worktree
-- of its own, nothing about jj and nothing bare. The <base>/main rule is about
-- the listing, not about a colocated wrapper: the primary is a working tree, and
-- the checkout named main under it is still the one the flow works in, so a new
-- directory lands inside the repository rather than beside it.
local holds_main = { { path = "/w/repo" }, { path = "/w/repo/main" }, { path = "/w/repo/feat" } }
eq("base: a plain repo with a main checkout is still its own base", M.base_dir(holds_main, "/w/repo/feat"), "/w/repo")
eq("main: a plain repo with a main checkout works in <base>/main", M.main_dir(holds_main, "/w/repo"), "/w/repo/main")
eq("workspace: a new directory is inside a plain repo with a main checkout", M.workspace_dir("/w/repo/main", "feat/x"), "/w/repo/feat-x")

-- A linked worktree sitting beside the primary instead of under a wrapper: the
-- listing's first record is still the primary the worktree was added from.
local linked = { { path = "/w/repo/main" }, { path = "/w/repo/feat" } }
eq("base: a linked worktree is based on the primary", M.base_dir(linked, "/w/repo/feat"), "/w/repo/main")

-- Two probes, three answers. jj wins wherever it answers, because a colocated
-- checkout answers both and it is jj that would mutate it.
eq("state: git only", M.vcs_state({ code = 1 }, { code = 0, stdout = "/w/foo\n" }), { vcs = "git", root = "/w/foo" })
eq("state: colocated jj", M.vcs_state({ code = 0, stdout = "/w/foo\n" }, { code = 0, stdout = "/w/foo\n" }), { vcs = "jj", root = "/w/foo" })
eq("state: non-colocated jj is jj", M.vcs_state({ code = 0, stdout = "/w/foo\n" }, { code = 128 }), { vcs = "jj", root = "/w/foo" })

-- A jj that answers 0 and prints no root still owns the directory: falling
-- through to git's answer here would send a git verb at a jj checkout.
local silent, silent_why = M.vcs_state({ code = 0 }, { code = 0, stdout = "/w/foo\n" })
eq("state: a jj that names no root is not git", silent, nil)
eq("state: a silent jj says why", type(silent_why), "string")

-- 124 is a probe that timed out, and no version of jj fixes that: the remedy
-- is a shorter answer, not an upgrade, so this message names neither a floor.
local timed_out, timeout_why = M.vcs_state({ code = 124 }, { code = 0, stdout = "/w/foo\n" })
eq("state: a hung probe is not a no", timed_out, nil)
eq("state: a hung probe says it timed out", (timeout_why or ""):find("timed out", 1, true) ~= nil, true)
eq("state: a hung probe prescribes no upgrade", (timeout_why or ""):find("0.47", 1, true), nil)

local none, why = M.vcs_state({ code = 1 }, { code = 128 })
eq("state: no checkout is nil", none, nil)
eq("state: no checkout says why", type(why), "string")

-- 127 is a binary that is not there and 124 is a probe that hung; neither is a
-- tool saying "not my checkout", so neither may be read as one -- the answer
-- has to name the floor the user's tool has to meet.
local refused, refusal = M.vcs_state({ code = 127 }, { code = 0, stdout = "/w/foo\n" })
eq("state: a probe that never ran is not a no", refused, nil)
eq("state: the refusal names the floor", (refusal or ""):find("0.47", 1, true) ~= nil, true)

-- A refusal that says why but not what to do leaves the reader where the
-- refusal found them, so the no-checkout answer carries the remedy too.
eq("state: no checkout says what to do", (select(2, M.vcs_state({ code = 1 }, { code = 128 })) or ""):find("Start", 1, true) ~= nil, true)

if fails > 0 then os.exit(1) end
print("ok " .. count .. " assertions")
