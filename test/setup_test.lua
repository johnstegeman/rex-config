-- Tests for the Rex-facing half of init.lua: setup(), project resolution and the
-- work_new action.
--
-- A stub `rex` global stands in for the app, so these run with no Rex server,
-- no git repository and no beads database: every call the module makes is
-- recorded, and the answers come from tables each test fills in. The stub's
-- shapes are the ones the real API hands back (rex.exec replies with ok, code,
-- stdout and stderr; the session and block helpers return nil plus a message
-- when they fail).

local here = (arg and arg[0] or ""):match("^(.*)/") or "."
local fails = 0
local count = 0

local function show(value)
  if value == nil then return "<nil>" end
  if type(value) == "table" then
    local parts = {}
    for i = 1, #value do parts[i] = show(value[i]) end
    -- A map table has no array part at all, so its keys have to be shown too:
    -- otherwise every map prints as {} and a failure names nothing.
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
-- element by element: a map table carries no array part, so looking only at
-- its elements compares every two maps equal -- which is how a declaration
-- that lost its `type`, or changed it, passed anyway.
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

-- The guard on the guard, as in action_test.lua: a map table whose value
-- changed, and one that lost its only key, each have to compare unequal, so
-- the comparison cannot quietly go back to element lists.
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

-- The guard on eq() itself, not only on same(), as in action_test.lua: the two
-- proofs above pass whichever comparison eq() uses, so re-inlining the old
-- element-wise one into eq() would leave every map assertion here passing no
-- matter what it was handed. A probe that has to fail proves the wiring; its
-- FAIL line is swallowed and the totals are put back afterwards.
do
  local fails_before, count_before = fails, count
  local saved_stderr, sink = io.stderr, io.open("/dev/null", "w")
  if sink ~= nil then
    io.stderr = sink
  end
  eq("the eq wiring probe", { type = "string" }, { type = "boolean" })
  if sink ~= nil then
    io.stderr = saved_stderr
    sink:close()
  end
  local recorded = fails - fails_before
  fails, count = fails_before, count_before
  eq("eq records a map mismatch", recorded, 1)
end

-- For messages, where only the part that names the problem matters.
local function contains(name, text, needle)
  count = count + 1
  if type(text) ~= "string" or not text:find(needle, 1, true) then
    fails = fails + 1
    io.stderr:write("FAIL " .. name .. "\n  got:  " .. show(text) .. "\n  want: a message containing " .. show(needle) .. "\n")
  end
end

-- The stub `rex` global. exec_replies and json_replies are keyed by what the
-- module asks for (a program name, a whole JSON document); process_reply is
-- what com.superlogical.terminal's process method answers.
local function stub_rex()
  local stub = {
    actions = {},
    warns = {},
    exec_calls = {},
    block_calls = {},
    layers = {},
    closed_layers = {},
    exec_replies = {},
    json_replies = {},
  }

  function stub.action(spec) stub.actions[#stub.actions + 1] = spec end

  function stub.log(level, message) stub.warns[#stub.warns + 1] = { level = level, message = message } end

  -- Anything this task's code does not call raises rather than answering: a stub
  -- that returned a plausible value would hide a future misuse instead of failing.
  local function unused(name)
    return function()
      error("setup_test: rex." .. name .. " was called, but no test stubs it", 2)
    end
  end

  stub.bind = unused("bind")
  stub.call = unused("call")

  -- nil is a program Rex could not start, which is also what the real one
  -- returns, with a message as its second value. A login-shell probe is one
  -- argv away from the command itself, so it answers by that instead.
  function stub.exec(argv, opts)
    stub.exec_calls[#stub.exec_calls + 1] = { argv = argv, cwd = opts and opts.cwd }
    local program = argv[1]
    if argv[2] == "-lc" then program = argv[3] end
    local reply = stub.exec_replies[program]
    if type(reply) == "function" then return reply(argv, opts) end
    if reply == nil then return nil, program .. ": executable file not found in PATH" end
    return reply
  end

  -- rex.json.decode does not raise on bad text: it returns nil and this message
  -- (measured against the running server), so the stub does the same.
  stub.json = {
    decode = function(text)
      local value = stub.json_replies[text]
      if value == nil then return nil, "rex.json.decode: text is not valid JSON" end
      return value
    end,
    encode = unused("json.encode"),
  }

  function stub.block_call(creator, method, request)
    stub.block_calls[#stub.block_calls + 1] = { creator = creator, method = method, request = request }
    if stub.process_reply == nil then return nil, "no terminal here" end
    return stub.process_reply
  end
  stub.block = { call = function(creator, method, request) return stub.block_call(creator, method, request) end }

  stub.session = {
    new_layer = function(request)
      stub.layers[#stub.layers + 1] = request
      return { layer_id = "layer:" .. #stub.layers, block_ids = { "block:" .. #stub.layers } }
    end,
    close_layer = function(request)
      stub.closed_layers[#stub.closed_layers + 1] = request
      return { revision = 1 }
    end,
  }

  stub.layout = { block = unused("layout.block") }
  return stub
end

local function fresh_rex()
  _G.rex = stub_rex()
  return _G.rex
end

local rex_stub = fresh_rex()
local M = dofile(here .. "/../init.lua")

-- What `git worktree list --porcelain` prints for the wrapper this flow is built
-- for: the bare repository at the wrapper root first, then the checkouts beside
-- it. This repository's own shape, and the one where the base and the probed
-- checkout are two different directories.
local WRAPPER_LISTING = "worktree /x/pmm-iris\nbare\n\n"
  .. "worktree /x/pmm-iris/main\nHEAD abc\nbranch refs/heads/main\n"

-- The commands detection runs, exactly as the module spells them. Every driver
-- in it goes through the login shell, where the user's tools are, so a reply is
-- filed under the whole command line rather than under a program name -- and
-- these four git reads and the jj pair are the ones the assertions count.
local JJ_PROBE = "jj workspace root"
local JJ_CONVERT = "jj git colocation enable"
local GIT_TOPLEVEL = "git --no-optional-locks rev-parse --show-toplevel"
local GIT_LISTING = "git --no-optional-locks worktree list --porcelain"
local GIT_COMMON =
  "git --no-optional-locks rev-parse --path-format=absolute --git-common-dir"

-- A stub that answers the way a project this flow can use does, so each refusal
-- test only has to break the one thing it is about.
--
-- The options are the one answer a test wants to change: `jj` is what the jj
-- probe says, `uncolocated` makes git blind to the repository until the
-- conversion has run, `convert` is what that conversion answers, and `toplevel`,
-- `listing` and `common` are the three git reads.
local function project_stub(options)
  options = options or {}
  local stub = fresh_rex()
  local converted = false

  stub.exec_replies[JJ_CONVERT] = function()
    if options.convert ~= nil then return options.convert end
    converted = true
    return { ok = true, code = 0,
      stdout = "Workspace successfully converted into a colocated Jujutsu/Git workspace.\n",
      stderr = "" }
  end

  -- jj runs and says no, which is what a plain git checkout looks like from here:
  -- a jj the login shell cannot find exits 127, which is a refusal naming the
  -- floor, so a stub that could not start would be testing that path instead.
  stub.exec_replies[JJ_PROBE] = function()
    if options.jj ~= nil then return options.jj end
    return { ok = false, code = 1, stdout = "",
      stderr = "Error: The repository does not exist: /x/pmm-iris/main\n" }
  end

  stub.exec_replies[GIT_TOPLEVEL] = function()
    if options.toplevel ~= nil then return options.toplevel end
    if options.uncolocated and not converted then
      return { ok = false, code = 128, stdout = "",
        stderr = "fatal: not a git repository (or any of the parent directories): .git\n" }
    end
    return { ok = true, code = 0, stdout = "/x/pmm-iris/main\n", stderr = "" }
  end
  stub.exec_replies[GIT_LISTING] = function()
    if options.listing ~= nil then return options.listing end
    return { ok = true, code = 0, stdout = WRAPPER_LISTING, stderr = "" }
  end
  stub.exec_replies[GIT_COMMON] = function()
    if options.common ~= nil then return options.common end
    return { ok = true, code = 0, stdout = "/x/pmm-iris/.git\n", stderr = "" }
  end

  stub.exec_replies["bd ready --json"] = { ok = true, code = 0, stdout = "[]", stderr = "" }
  stub.process_reply = {
    foreground = { name = "pi", cwd = "/x/pmm-iris/main" },
    child = { name = "login" },
  }
  return stub
end

local function action_names(actions)
  local names = {}
  for i, spec in ipairs(actions) do names[i] = spec.name end
  return names
end

-- The login shell is the module's SHELL, and the stub answers for it by that
-- same path.
local function shell()
  return os.getenv("SHELL") or "/bin/sh"
end

-- What a recorded call ran: the program itself, or the command a login-shell
-- probe handed to the shell.
local function program(call)
  if call.argv[2] == "-lc" then return call.argv[3] end
  return call.argv[1]
end

-- The first exec call that ran NAME, so assertions do not count how many probes
-- the module made before it.
local function call_for(stub, name)
  for _, call in ipairs(stub.exec_calls) do
    if program(call) == name then return call end
  end
end

-- Every exec call that ran COMMAND, in the order the module made them. Every
-- driver in this module goes through the login shell, so a command is the whole
-- line the shell was handed: which read is which, and how often it ran, is what
-- these assertions are about.
local function calls_for(stub, command)
  local found = {}
  for _, call in ipairs(stub.exec_calls) do
    if program(call) == command then found[#found + 1] = call end
  end
  return found
end

-- The first call that ran COMMAND. An empty table rather than nil, so a command
-- that never ran is a named FAIL and not a Lua error.
local function call_with(stub, command)
  return calls_for(stub, command)[1] or {}
end

-- How many times COMMAND ran, for the assertions about a command that runs once
-- and never again.
local function times(stub, command)
  return #calls_for(stub, command)
end

-- How many of the module's commands ask git anything, whatever they ask: the
-- count is what pins "three reads" when the reads themselves are pinned below.
local function git_reads(stub)
  local count = 0
  for _, call in ipairs(stub.exec_calls) do
    if tostring(program(call)):find("^git ") ~= nil then count = count + 1 end
  end
  return count
end

-- setup() -------------------------------------------------------------------

eq("setup returns the module", M.setup{} == M, true)
eq("agent default", M.options.agent, "pi")
eq("agent_args default", M.options.agent_args, {})
eq("bead_prompt default", M.options.bead_prompt, "/brainstorming for bead {id}")
-- The default says nothing: a branch with no bead is usually started with no
-- instruction at all, so the prompt question opens empty.
eq("no_bead_prompt default", M.options.no_bead_prompt, "")
-- Unset, so the picker resolves the remote's own default branch rather than
-- being told one here: a configured base moves the cycle's first entry instead.
eq("base default", M.options.base, nil)
eq("script default is new-work.sh", (tostring(M.options.script):match("/new%-work%.sh$") ~= nil), true)
local script_file = io.open(tostring(M.options.script), "r")
eq("script default exists beside the module", script_file ~= nil, true)
if script_file then script_file:close() end

eq("setup registers one action", #rex_stub.actions, 1)
eq("action names", action_names(rex_stub.actions), { "work_new" })
eq("work_new title", rex_stub.actions[1].title, "New work: from a bead…")
eq("work_new category", rex_stub.actions[1].category, "New work")
eq("work_new run", type(rex_stub.actions[1].run), "function")
-- The float is gone, and the action that existed only to take its hand-back went
-- with it: the key asks its own questions now.
eq("work_new_go is not registered", M.work_new_go, nil)
-- The float's geometry option went with the float.
eq("bounds is not an option any more", M.options.bounds, nil)
local ok_bounds = pcall(M.setup, { bounds = { 0, 0, 1, 1 } })
eq("a bounds setting is still accepted as an unknown option", ok_bounds, true)
eq("a bounds setting is not kept", M.options.bounds, nil)

M.setup{ agent = "claude" }
eq("a caller's agent wins", M.options.agent, "claude")

local warns_before = #rex_stub.warns
M.setup{ nope = 1 }
eq("an unknown option warns exactly once", #rex_stub.warns - warns_before, 1)
eq("the warning's level", rex_stub.warns[#rex_stub.warns].level, "warn")
contains("the warning names the option", rex_stub.warns[#rex_stub.warns].message, "nope")
eq("an unknown option is not kept", M.options.nope, nil)
eq("an unknown option leaves the others alone", M.options.agent, "claude")
eq("a repeated setup registers nothing new", #rex_stub.actions, 1)

-- A string where a list belongs is one ipairs away from failing in the middle of
-- building a tab, so setup refuses it by name.
local ok_args, args_message = pcall(M.setup, { agent_args = "--thinking high" })
eq("a non-table agent_args is refused", ok_args, false)
contains("a non-table agent_args names the option", args_message, "agent_args")
eq("a refused agent_args leaves the option a list", type(M.options.agent_args), "table")

-- A table with one bad value applies none of it: the refusal comes before
-- anything is assigned, which is `setup`'s two visible passes (validate, then
-- assign).
--
-- The table is plain on purpose. An earlier version fixed the iteration order
-- with a `__pairs` metamethod, which only some interpreters honour -- Lua 5.4
-- removed it and LuaJIT never has it on -- so the assertion would have been
-- order-dependent where it mattered most. A plain table gives the guarantee for
-- every order instead: on any interpreter and any hash seed, a correct `setup`
-- leaves every option as it was. What a plain table cannot do is promise to
-- notice a single-pass regression on every run -- a single pass applies
-- whatever it meets before the bad key, which is some keys in some orders -- so
-- this is a guard, not a proof, and this comment is the honest half of it.
local options_before = {}
for key, value in pairs(M.options) do options_before[key] = value end
local ok_mixed, mixed_message = pcall(M.setup, {
  bead_prompt = "work on {id}", agent = "aider", agent_args = "--thinking high",
})
eq("a table with one bad value is refused", ok_mixed, false)
contains("a table with one bad value names the option", mixed_message, "agent_args")
eq("a table with one bad value applies none of it", M.options, options_before)

-- project_for() -------------------------------------------------------------

-- The two probes and the two git reads after them all go through the login
-- shell, because that is where the user's tools are: Rex hands an action a
-- minimal PATH that knows neither mise nor Homebrew, and jj is not on it at all.
-- So the whole command line is what is asserted, and the directory travels as the
-- process's own.
local stub = project_stub()
local project, message = M.project_for("/x/pmm-iris/main")
eq("jj is asked for the workspace root in the login shell", call_for(stub, JJ_PROBE).argv,
  { shell(), "-lc", JJ_PROBE })
eq("jj is asked in the directory the flow was started in", call_for(stub, JJ_PROBE).cwd,
  "/x/pmm-iris/main")
eq("the git probe asks for the toplevel in the login shell", call_for(stub, GIT_TOPLEVEL).argv,
  { shell(), "-lc", GIT_TOPLEVEL })
eq("the git probe runs in the directory the flow was started in",
  call_with(stub, GIT_TOPLEVEL).cwd, "/x/pmm-iris/main")
eq("the listing is read through the login shell", call_with(stub, GIT_LISTING).argv,
  { shell(), "-lc", GIT_LISTING })
eq("the listing runs in the probed checkout", call_with(stub, GIT_LISTING).cwd,
  "/x/pmm-iris/main")
eq("the common directory is read for the name", call_with(stub, GIT_COMMON).argv,
  { shell(), "-lc", GIT_COMMON })
eq("the common directory is read in the probed checkout", call_with(stub, GIT_COMMON).cwd,
  "/x/pmm-iris/main")
-- In a colocated jj checkout git may never take a lock, so the flag is on every
-- read -- and no path is spliced into a command line, which is why each of these
-- is one constant line.
eq("git is read three times, and only with --no-optional-locks", git_reads(stub), 3)

eq("the vcs that owns the directory", project and project.vcs, "git")
eq("the root is the checkout the probes named", project and project.root,
  "/x/pmm-iris/main")
eq("the base is the bare wrapper", project and project.base, "/x/pmm-iris")
eq("main is the checkout beside the wrapper", project and project.main,
  "/x/pmm-iris/main")
eq("the name comes from the common directory", project and project.name, "pmm-iris")
eq("a directory that needed no change has no notice", project and project.notices, {})

-- A colocated jj checkout is jj's for every mutation and git's for every read, so
-- it answers jj and converts nothing -- the listing is a read and still runs.
stub = project_stub{ jj = { ok = true, code = 0, stdout = "/x/pmm-iris/main\n", stderr = "" } }
project = M.project_for("/x/pmm-iris/main")
eq("a colocated checkout is a jj project", project and project.vcs, "jj")
eq("a colocated checkout still reads git for the listing", times(stub, GIT_LISTING), 1)
eq("a colocated checkout converts nothing", times(stub, JJ_CONVERT), 0)
eq("a colocated checkout has no notice", project and project.notices, {})

-- A non-colocated jj checkout answers jj and nothing of git's. It is converted
-- in place by jj's own command -- git never mutates a jj checkout -- and the
-- notice belongs to the call that did it.
stub = project_stub{ jj = { ok = true, code = 0, stdout = "/x/pmm-iris/main\n", stderr = "" },
  uncolocated = true }
project = M.project_for("/x/pmm-iris/main")
eq("a non-colocated checkout converts in place", call_with(stub, JJ_CONVERT).cwd,
  "/x/pmm-iris/main")
eq("a non-colocated checkout is a jj project", project and project.vcs, "jj")
eq("a non-colocated checkout reports one notice", project and #project.notices, 1)
contains("the notice names the directory it converted", project and project.notices[1],
  "/x/pmm-iris/main")
contains("the notice names the conversion", project and project.notices[1],
  "with jj git colocation enable")
-- The notice is a line a person reads, so it is a sentence: it opens by saying
-- what happened and ends like one, rather than trailing off as a clause.
eq("the notice is a sentence", (project and project.notices[1] or ""):match("^Converted .*%.$") ~= nil,
  true)
eq("a converted checkout still answers its base", project and project.base, "/x/pmm-iris")
eq("a converted checkout still answers main", project and project.main,
  "/x/pmm-iris/main")

project = M.project_for("/x/pmm-iris/main")
eq("a second call converts nothing", times(stub, JJ_CONVERT), 1)
eq("a second call reports no notice", project and project.notices, {})

-- A conversion that fails is a loud error carrying jj's own words, never a flow
-- that carries on in a checkout git cannot read.
stub = project_stub{
  jj = { ok = true, code = 0, stdout = "/x/pmm-iris/main\n", stderr = "" },
  uncolocated = true,
  convert = { ok = false, code = 1, stdout = "",
    stderr = "Error: could not write .git\nsecond line\n" },
}
local converted, converted_message = M.project_for("/x/pmm-iris/main")
eq("a conversion that fails is an error", converted, nil)
contains("a failed conversion carries jj's own words", converted_message,
  "could not turn /x/pmm-iris/main into a colocated jj checkout: Error: could not write .git")
contains("a failed conversion says what to run", converted_message,
  "jj git colocation enable")

-- The wrapper root itself is a bare repository, so the toplevel probe has no
-- working tree to name there. That directory is where the wrapper's .beads lives
-- and where the key is pressed, so it is a start point: the listing is what says
-- it is the wrapper, and its first record is both the root and the base.
stub = project_stub{ toplevel = { ok = false, code = 128, stdout = "",
  stderr = "fatal: this operation must be run in a work tree\n" } }
project = M.project_for("/x/pmm-iris")
eq("a bare wrapper root is a git project", project and project.vcs, "git")
eq("a bare wrapper root is its own root", project and project.root, "/x/pmm-iris")
eq("a bare wrapper root is its own base", project and project.base, "/x/pmm-iris")
eq("a bare wrapper root keeps main beside it", project and project.main,
  "/x/pmm-iris/main")
eq("a bare wrapper root is named after the wrapper", project and project.name, "pmm-iris")
eq("a bare wrapper root changes nothing", project and project.notices, {})
eq("the wrapper root is listed from the directory that was probed",
  call_with(stub, GIT_LISTING).cwd, "/x/pmm-iris")
eq("the wrapper root is named from there too", call_with(stub, GIT_COMMON).cwd,
  "/x/pmm-iris")

-- ... and the same bare root whose main is a COLOCATED jj WORKSPACE is a jj
-- project, not a git one: the wrapper the recipes build keeps its one jj repo
-- inside main, so nothing at the root answers for jj and detection has to ask
-- jj inside <root>/main. Nothing is converted on the strength of it: the root
-- is a bare repository git reads fine, so there is no checkout here to
-- colocate (the conversion is for a jj workspace git cannot see).
--
-- The reply is keyed on the directory the probe was handed, which a table filed
-- under the command alone cannot express -- the same command has to answer
-- differently at the root and in main -- and which needs no change to the
-- stub: a reply may be a function of the call, as several below already are.
stub = project_stub{ toplevel = { ok = false, code = 128, stdout = "",
  stderr = "fatal: this operation must be run in a work tree\n" } }
stub.exec_replies[JJ_PROBE] = function(_, opts)
  local cwd = type(opts) == "table" and opts.cwd or nil
  if cwd == "/x/pmm-iris/main" then
    return { ok = true, code = 0, stdout = "/x/pmm-iris/main\n", stderr = "" }
  end
  return { ok = false, code = 1, stdout = "",
    stderr = "Error: The repository does not exist: " .. tostring(cwd) .. "\n" }
end
project = M.project_for("/x/pmm-iris")
eq("a bare wrapper whose main is a jj workspace is a jj project",
  project and project.vcs, "jj")
eq("a jj wrapper root is its own root", project and project.root, "/x/pmm-iris")
eq("a jj wrapper root is its own base", project and project.base, "/x/pmm-iris")
eq("a jj wrapper root keeps main beside it", project and project.main,
  "/x/pmm-iris/main")
eq("a jj wrapper root changes nothing", project and project.notices, {})
eq("a jj wrapper root runs no conversion", times(stub, JJ_CONVERT), 0)
eq("the bare root's listing is read at the root", call_with(stub, GIT_LISTING).cwd,
  "/x/pmm-iris")
eq("jj is asked inside main to tell a jj wrapper from a git one",
  (calls_for(stub, JJ_PROBE)[2] or {}).cwd, "/x/pmm-iris/main")
-- ... and exactly twice, so the index above is not a guess: a third probe would
-- make [2] mean something else, and a wrapper is asked in main only once.
eq("a wrapper root is probed exactly twice", #calls_for(stub, JJ_PROBE), 2)
-- A jj that ran, exited 0 and named no root is a refusal of its own, and it is
-- not the wrapper's bare root: jj said this directory is its and named nothing,
-- so the listing is never read on its behalf. The refusal is vcs_state's, so the
-- remedy is the one that fits a jj which demonstrably ran -- look again, not
-- install a newer one.
stub = project_stub{ jj = { ok = true, code = 0, stdout = "", stderr = "" } }
stub.exec_replies[GIT_TOPLEVEL] = { ok = false, code = 128, stdout = "",
  stderr = "fatal: this operation must be run in a work tree\n" }
local silent, silent_message = M.project_for("/x/pmm-iris")
eq("a jj that names no root is not a bare wrapper root", silent, nil)
contains("a jj that names no root says what jj answered", silent_message,
  "jj answered but named no workspace root")
contains("a jj that ran prescribes no install", silent_message,
  "run jj workspace root in it")
eq("a jj that named no root never reaches the listing", times(stub, GIT_LISTING), 0)

-- A directory git cannot name whose listing opens with a working tree is not a
-- wrapper: there is no bare root for the worktrees to hang off, so the refusal
-- stands rather than being answered with a made-up one.
stub = project_stub{ toplevel = { ok = false, code = 128, stdout = "",
  stderr = "fatal: this operation must be run in a work tree\n" },
  listing = { ok = true, code = 0,
    stdout = "worktree /x/pmm-iris/main\nHEAD abc\nbranch refs/heads/main\n", stderr = "" } }
contains("a listing that opens with a worktree is still a refusal",
  select(2, M.project_for("/x/pmm-iris")), "neither a git worktree nor a jj workspace")

-- Neither probe naming a root is not a project: the message says that, and where
-- the flow can be started instead. A directory that is no repository at all
-- refuses every read below, which is what keeps the bare-root answer above from
-- turning into "any directory is a project".
stub = project_stub{ toplevel = { ok = false, code = 128, stdout = "",
  stderr = "fatal: not a git repository (or any of the parent directories): .git\n" },
  listing = { ok = false, code = 128, stdout = "",
    stderr = "fatal: not a git repository (or any of the parent directories): .git\n" } }
local none, none_message = M.project_for("/tmp")
eq("a directory in neither a worktree nor a workspace returns nil", none, nil)
contains("a directory in neither is named as neither", none_message,
  "neither a git worktree nor a jj workspace")
contains("a directory in neither says where to start", none_message, "Start the flow")

-- A probe that could not start at all is not a tool saying no: a machine without
-- jj must not look like a plain git repository, so it is refused by floor.
stub = project_stub()
stub.exec_replies[JJ_PROBE] = { ok = false, code = 127, stdout = "",
  stderr = "zsh: command not found: jj\n" }
eq("a jj that did not run is a refusal naming its floor",
  select(2, M.project_for("/x/pmm-iris/main")),
  "jj did not run (exit 127); jj 0.47 or newer is required")

stub = project_stub()
stub.exec_replies[GIT_TOPLEVEL] = { ok = false, code = 127, stdout = "",
  stderr = "sh: git: command not found\n" }
eq("a git that did not run is a refusal naming its floor",
  select(2, M.project_for("/x/pmm-iris/main")),
  "git did not run (exit 127); git 2.31 or newer is required")

-- A jj workspace whose git did not run is not converted on that git's behalf: the
-- conversion is a change, and a git that never saw the checkout said nothing
-- about whether it needs one. The listing's own failure is what a person reads.
stub = project_stub{ jj = { ok = true, code = 0, stdout = "/x/pmm-iris/main\n", stderr = "" } }
stub.exec_replies[GIT_TOPLEVEL] = { ok = false, code = 127, stdout = "",
  stderr = "sh: git: command not found\n" }
stub.exec_replies[GIT_LISTING] = { ok = false, code = 127, stdout = "",
  stderr = "sh: git: command not found\n" }
eq("a jj workspace with no git is not converted", times(stub, JJ_CONVERT), 0)
eq("a jj workspace with no git fails on the listing",
  select(2, M.project_for("/x/pmm-iris/main")),
  "git could not list the worktrees of /x/pmm-iris/main: sh: git: command not found")

-- A relative common directory names no project: the plain form of the command
-- prints ".git", which project_from_common_dir refuses rather than turn into
-- empty strings.
stub = project_stub{ common = { ok = true, code = 0, stdout = ".git\n", stderr = "" } }
local relative, relative_message = M.project_for("/x/pmm-iris/main")
eq("a relative common dir returns nil", relative, nil)
contains("a relative common dir names the directory", relative_message, "/x/pmm-iris/main")
contains("a relative common dir says what to run", relative_message, "rev-parse")

-- An unreadable listing is not a listing without a main checkout, and the message
-- carries git's own first line rather than the whole story.
stub = project_stub{ listing = { ok = false, code = 1, stdout = "",
  stderr = "fatal: not a git repository\nsecond line\n" } }
eq("a listing that fails says why", select(2, M.project_for("/x/pmm-iris/main")),
  "git could not list the worktrees of /x/pmm-iris/main: fatal: not a git repository")

stub = project_stub{ common = { ok = false, code = 128, stdout = "",
  stderr = "fatal: bad object HEAD\n" } }
eq("a common directory that cannot be named says why",
  select(2, M.project_for("/x/pmm-iris/main")),
  "git could not name the common directory of /x/pmm-iris/main: fatal: bad object HEAD")

-- has_beads() ---------------------------------------------------------------

stub = fresh_rex()
stub.exec_replies["bd ready --json"] = { ok = true, code = 0, stdout = "[]", stderr = "" }
eq("has_beads true", M.has_beads("/x/main"), true)
eq("bd ready is run in the login shell", call_for(stub, "bd ready --json").argv,
  { shell(), "-lc", "bd ready --json" })
eq("bd ready runs in the main worktree", call_for(stub, "bd ready --json").cwd, "/x/main")
stub.exec_replies["bd ready --json"] = { ok = false, code = 1, stdout = "",
  stderr = "Error: no beads database found\nHint: run 'bd where'\n" }
local beads, beads_reason = M.has_beads("/x/main")
eq("has_beads false", beads, false)
eq("bd reporting no database is no reason to give", beads_reason, nil)

-- bd ran but failed for a reason of its own: a broken mise shim is the real one.
stub.exec_replies["bd ready --json"] = { ok = false, code = 1, stdout = "",
  stderr = "mise ERROR bd is not a valid shim.\nsecond line\n" }
beads, beads_reason = M.has_beads("/x/main")
eq("has_beads false", beads, false)
eq("bd failing on its own reports why", beads_reason,
  "bd failed in /x/main: mise ERROR bd is not a valid shim.")

-- bd ran and failed without saying anything: it still ran.
stub.exec_replies["bd ready --json"] = { ok = false, code = 2, stdout = "", stderr = "" }
beads, beads_reason = M.has_beads("/x/main")
eq("a silent bd failure still counts as a run", beads_reason, "bd failed in /x/main: no error output")

-- bd could not even start.
stub.exec_replies["bd ready --json"] = nil
beads, beads_reason = M.has_beads("/x/main")
eq("has_beads false when bd cannot start", beads, false)
eq("bd that cannot start reports why", beads_reason,
  "bd could not be run in /x/main: bd ready --json: executable file not found in PATH")

-- agents is the agent question's list, so a string here is the same mistake as a
-- string agent_args, and a name that is not a name would reach the question as
-- nothing at all. pairs() cannot carry a nil, so the unset state is put back by
-- hand.
M.options.agents = nil
eq("agents has no default of its own", M.options.agents, nil)
local ok_agents, agents_message = pcall(M.setup, { agents = "pi" })
eq("a non-table agents is refused", ok_agents, false)
contains("a non-table agents names the option", agents_message, "agents")
eq("a refused agents leaves the option unset", M.options.agents, nil)
local ok_blank, blank_message = pcall(M.setup, { agents = { "pi", "" } })
eq("an empty agent name is refused", ok_blank, false)
contains("an empty agent name names the option", blank_message, "agents")
local ok_number, number_message = pcall(M.setup, { agents = { 3 } })
eq("a number in agents is refused", ok_number, false)
contains("a number in agents names the option", number_message, "agents")

if fails > 0 then os.exit(1) end
print("ok " .. count .. " assertions")
