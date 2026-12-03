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

-- For messages, where only the part that names the problem matters.
local function contains(name, text, needle)
  count = count + 1
  if type(text) ~= "string" or not text:find(needle, 1, true) then
    fails = fails + 1
    io.stderr:write("FAIL " .. name .. "\n  got:  " .. show(text)
      .. "\n  want: a message containing " .. show(needle) .. "\n")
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

-- The guard on eq() itself, as in the other two files: the two proofs above pass
-- whichever comparison eq() uses, so re-inlining the old element-wise one into
-- eq() would leave this file passing no matter what it was handed. A probe that
-- has to fail proves the wiring; its FAIL line is swallowed and the totals are
-- put back afterwards.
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

eq("version", M.version, "0.1.0")
eq("render_prompt", M.render_prompt("/brainstorming for bead {id} ({title}) {id}", { id = "pmm-iris-58h", title = "Diff path" }),
   "/brainstorming for bead pmm-iris-58h (Diff path) pmm-iris-58h")
eq("render_prompt missing key", M.render_prompt("x{b}y", {}), "xy")
eq("project_from_common_dir", M.project_from_common_dir("/x/pmm-iris/.git").name, "pmm-iris")
eq("project_from_common_dir root", M.project_from_common_dir("/x/pmm-iris/.git/").root, "/x/pmm-iris")
eq("project_from_common_dir relative", M.project_from_common_dir(".git"), nil)
-- A value that is not a path at all, as a wrong argument or a decoded null would
-- be: nil rather than a Lua error.
eq("project_from_common_dir non-string", M.project_from_common_dir(42), nil)
eq("project_from_common_dir nil", M.project_from_common_dir(nil), nil)

-- The rows new-work.sh prints, and what that script's verbs mean field by field.

eq("a row is split on its tabs", M.parse_rows("a\tb\tc\td\n"), { { "a", "b", "c", "d" } })
eq("an empty field is a field", M.parse_rows("a\t\tb")[1], { "a", "", "b" })
eq("a trailing empty field is a field too", M.parse_rows("a\t")[1], { "a", "" })
eq("an empty line is no row at all", M.parse_rows("a\t1\n\n"), { { "a", "1" } })
eq("a line without a trailing newline is still a row", M.parse_rows("a\t1"), { { "a", "1" } })
eq("a carriage return is not part of a field", M.parse_rows("a\t1\r\n")[1], { "a", "1" })
eq("no text is no rows", M.parse_rows(nil), {})

eq("a bead row carries the four fields it prints",
  M.bead_rows("p-1\tDiff the thing\tbug\t2\n"),
  { { id = "p-1", title = "Diff the thing", issue_type = "bug", priority = "2" } })
-- A bead bd gave no priority to prints an empty last field, and it stays empty:
-- a made-up rank would be shown as one.
eq("a missing priority is empty", M.bead_rows("p-1\tTitle\ttask\t")[1].priority, "")
-- A producer that is not bd itself can still make the title a number, and the
-- title is what the row shows.
eq("the title is the second field", M.bead_rows("p-1\t42\ttask\t1")[1].title, "42")

eq("a base row is a ref and the remote it lives on",
  M.base_rows("origin/main\torigin\n@\t\n"),
  { { ref = "origin/main", remote = "origin" }, { ref = "@", remote = "" } })
-- The script prints no row without a ref -- there is no "let the tool choose"
-- answer left to carry as an empty one -- but a row that somehow has none still
-- parses, because the parser reads fields rather than rejecting what it finds.
eq("a base row with no ref still parses", M.base_rows("\t\n")[1].ref, "")

-- The rows that are answers rather than data carry ids no real answer can be: a
-- NUL is what makes that impossible rather than unlikely.
eq("the no-bead row cannot collide with a bead id", M.NO_BEAD, "\0none")
eq("the no-agent row cannot collide with an agent name", M.NO_AGENT, "\0none")
-- There is no third sentinel: the base question's rows are all refs, so nothing
-- has to stand in for a tool's own choice any more.
eq("the tool-default base row is gone", M.WT_DEFAULT, nil)

-- The bead question's rows: what the person reads -- title, id, type, rank and
-- an icon to tell one kind of work from another -- then the row that says this
-- can start without a bead.
do
  local items = M.bead_items({
    { id = "p-1", title = "Diff the thing", issue_type = "bug", priority = "2" },
    { id = "p-2", title = "Something else", issue_type = "epic", priority = "" },
    { id = "p-3", title = "A third", issue_type = "nonsense", priority = "1" },
  })
  eq("one row per bead, then the no-bead row", #items, 4)
  eq("a bead's row is its title", items[1].title, "Diff the thing")
  eq("the subtitle names the id and the type", items[1].subtitle, "p-1 · bug")
  eq("the detail is the priority", items[1].detail, "P2")
  eq("a bug is a branch", items[1].icon, "branch")
  eq("an epic is a package", items[2].icon, "package")
  eq("no priority is no detail", items[2].detail, nil)
  eq("an unknown type is a document", items[3].icon, "document")
  eq("the last row is the no-bead answer", items[4].id, M.NO_BEAD)
  eq("the no-bead row still says what it is",
    items[4].title, "No bead: a branch and an agent only")
end

eq("the bead question names the project to choose from",
  M.bead_question_title("pmm-iris", { { id = "p-1" } }), "Bead for pmm-iris")
-- The one row an empty listing leaves is the no-bead row, so the title is the
-- only place the empty listing can be said at all.
eq("an empty listing says so in the title",
  M.bead_question_title("pmm-iris", {}), "no ready beads in pmm-iris")

-- The base question's rows: the script's first row is the one a bare Return
-- takes, and every row names the ref the new branch starts from.
do
  local items = M.base_items({
    { ref = "origin/main", remote = "origin" },
    { ref = "@", remote = "" },
    { ref = "", remote = "" },
  })
  eq("one row per ref, and no row for an empty ref", #items, 2)
  eq("a ref is its own title", items[1].title, "origin/main")
  eq("a ref on a remote says so", items[1].subtitle, "on origin")
  eq("a ref is a branch", items[1].icon, "branch")
  eq("a local ref has nothing to fetch", items[2].subtitle, "")
end

-- The agent question's rows: the configured names in order, then none.
do
  local items = M.agent_items({ "pi", "claude" })
  eq("one row per name, then none", #items, 3)
  eq("a name is its own title", { items[1].title, items[2].title }, { "pi", "claude" })
  eq("the last row starts nothing", items[3].id, M.NO_AGENT)
  eq("the none row says what it is", items[3].title, "(none)")
  eq("an empty name is not a row", #M.agent_items({ "", "pi" }), 2)
end

-- A branch becomes a directory by one rule, and that rule is what decides whether
-- two names can share one: `feat/x` and `feat-x` both become `feat-x`, so the
-- second one is refused before anything is created rather than made into the same
-- directory.
eq("a branch's slashes become dashes in its directory name",
  M.sanitize_branch("bug/58h"), "bug-58h")
eq("a colon and a backslash go too", M.sanitize_branch("a:b\\c"), "a-b-c")
eq("a name is a name", M.worktree_problem("bug-58h"), nil)
eq("a path is refused", M.worktree_problem("a/b"),
  "a worktree name is a name, not a path: a/b")
eq("a backslash is a separator too", M.worktree_problem("a\\b"),
  "a worktree name is a name, not a path: a\\b")
eq("the directory itself is refused", M.worktree_problem("."),
  "a worktree name cannot be .")
eq("the parent directory is refused", M.worktree_problem(".."),
  "a worktree name cannot be ..")

do
  eq("a branch's own directory name is the worktree name",
    M.worktree_name("feat/x", {}), "feat-x")
  eq("a name nothing else uses is its own directory",
    M.worktree_name("feat/x", { { name = "main", dir = "main", is_branch = true } }),
    "feat-x")

  -- A name is what a directory is made of, so an empty one is no directory at
  -- all: the refusal says what to type instead.
  local blank, blank_why = M.worktree_name("", {})
  eq("an empty name is refused", blank, nil)
  contains("the empty refusal says what to do", blank_why, "keep the branch's own")

  -- One directory, two names: feat/x is checked out at feat-x, and a request for
  -- feat-x would be that same directory. Both names are said, and so is the
  -- directory, because that is the only way to see the collision.
  local name, why = M.worktree_name("feat-x",
    { { name = "feat/x", dir = "feat-x", is_branch = true } })
  eq("a name whose directory a checkout already has is refused", name, nil)
  contains("the refusal names the branch that already has it", why, "feat/x")
  -- The needle is the sentence the asked-for name appears in, not the bare
  -- "feat-x": the directory is feat-x too, so "feat-x" alone would pass for the
  -- directory being named and prove nothing about the request.
  contains("the refusal names the name that was asked for", why,
    "and feat-x would be that")
  contains("the refusal names the directory", why, "directory feat-x")
  contains("the refusal says what to do about it", why, "a name of its own")

  -- A directory-only record -- a jj workspace is one -- has no branch to name, so
  -- the refusal names the directory it holds and the branch that would have had
  -- to live in it.
  local detached, detached_why = M.worktree_name("feat/y",
    { { name = "feat-y", dir = "feat-y" } })
  eq("a directory this project already has is refused", detached, nil)
  contains("the refusal names the branch that was asked for", detached_why, "feat/y")
  contains("the refusal names the directory", detached_why, "directory feat-y")

  -- ... and the main checkout itself is not beside itself either: a jj wrapper
  -- lists its main workspace as a detached record, so that is the shape here.
  local at_main, at_main_why = M.worktree_name("main",
    { { name = "main", dir = "main", primary = true } })
  eq("the main checkout's own directory is refused", at_main, nil)
  contains("the refusal says it is the main checkout", at_main_why,
    "is the main checkout itself")
  eq("the refusal does not call the main checkout its own sibling",
    (at_main_why or ""):find("beside the main checkout", 1, true), nil)

  -- The same branch, already checked out: no second checkout of it. The name and
  -- the directory can differ -- this workspace's own branch lives in main -- so
  -- the directory the refusal names has to be the real one, and the remedy is the
  -- checkout that exists rather than a name of its own.
  local same, same_why = M.worktree_name("feat/826",
    { { name = "feat/826", dir = "main", is_branch = true } })
  eq("a branch that is already checked out is refused", same, nil)
  contains("the refusal names the branch", same_why, "feat/826")
  contains("the refusal names the directory it really lives in", same_why, "at main")
  contains("the refusal sends the person to that checkout", same_why, "open that checkout")

  -- The checkout that IS the main checkout says so: "beside the main checkout"
  -- about main itself would point the reader at a sibling that does not exist.
  local here, here_why = M.worktree_name("main",
    { { name = "main", dir = "main", is_branch = true, primary = true } })
  eq("a branch checked out in the main checkout is refused", here, nil)
  contains("the refusal says the checkout is the main one", here_why,
    "at the main checkout itself")
  eq("the refusal does not call main its own sibling",
    (here_why or ""):find("beside the main checkout", 1, true), nil)
end

-- Whether a name is already a branch, read from a probe's own reply. There are
-- three answers -- it is there, it is not, and the probe could not run -- and
-- the last is a create rather than an attach guessed at.
do
  -- git prints the commit `rev-parse --verify --quiet` resolved for a branch
  -- that exists; jj prints the bookmark `bookmark list` matched. Either output
  -- is the name, and the name is the answer.
  eq("a branch git resolves is taken",
    M.name_taken({ ok = true, code = 0, stdout = "abc1234\n", stderr = "" }), true)
  eq("a bookmark jj lists is taken",
    M.name_taken({ ok = true, code = 0, stdout = "feat/x\n", stderr = "" }), true)

  -- And the two silences that mean "not taken", whose exit codes disagree: git
  -- exits 1, jj exits 0 with a warning on stderr. Neither status is the answer,
  -- so both read the same here.
  eq("git's silent exit 1 is not taken",
    M.name_taken({ ok = false, code = 1, stdout = "", stderr = "" }), false)
  eq("jj's silent exit 0 is not taken",
    M.name_taken({ ok = true, code = 0, stdout = "",
      stderr = "Warning: No matching bookmarks for names: feat/x\n" }), false)
  eq("an answer with no name in it is not taken",
    M.name_taken({ ok = true, code = 0, stdout = "\n", stderr = "" }), false)

  -- A probe that could not run answers neither yes nor no, so it is not a yes:
  -- the flow creates, and a create that cannot work says so in the pane.
  eq("a probe that could not start is not a yes", M.name_taken(nil), false)
  eq("a shell with no git answers 127, which is not a yes",
    M.name_taken({ ok = false, code = 127, stdout = "", stderr = "sh: git: not found\n" }),
    false)
end

-- A branch with no bead to name it: a name and not a number, and one a test can
-- repeat by handing in its own picker.
eq("a random name is a feat branch of two words",
  M.random_branch_name(function() return 1 end), "feat/amber-badger")
eq("the two picks choose independently",
  M.random_branch_name((function()
    local n = 0
    return function() n = n + 1; return n end
  end)()),
  "feat/amber-beacon")
do
  local name = M.random_branch_name()
  eq("the generated name is a feat branch",
    name:match("^feat/[a-z]+%-[a-z]+$") ~= nil, true)
end

-- Where the agent memory lives, and what a state file means. Both are pure so
-- that the rule is pinned here rather than only in a run against a home
-- directory a test must not touch.

eq("an absolute XDG_STATE_HOME is the location",
  M.state_dir_for("/state", "/home/j"), "/state/rex-config")
eq("the state file is the one file in it",
  M.state_file_for("/state", "/home/j"), "/state/rex-config/state")
-- XDG says a relative XDG_STATE_HOME counts as unset: joining one to nothing
-- would put the file under whatever directory the run happened in.
eq("a relative XDG_STATE_HOME is not a location",
  M.state_dir_for("state", "/home/j"), "/home/j/.local/state/rex-config")
eq("with no XDG_STATE_HOME the home directory decides",
  M.state_dir_for(nil, "/home/j"), "/home/j/.local/state/rex-config")
eq("with neither there is still a path, not an error",
  M.state_dir_for(nil, nil), "/.local/state/rex-config")

eq("a remembered agent is read back",
  M.agent_from_state("agent=claude\n"), "claude")
-- The format is one key written whole, so the first line is the answer and a
-- value can be anything after the "=" -- including nothing, which is the
-- remembered "none".
eq("the first agent line is the answer",
  M.agent_from_state("agent=pi\nagent=claude\n"), "pi")
eq("a remembered none is the empty string, not nothing remembered",
  M.agent_from_state("agent=\n"), "")
eq("a file with no agent line remembers nothing",
  M.agent_from_state("other=1\n"), nil)
eq("an empty file remembers nothing", M.agent_from_state(""), nil)
eq("no file at all remembers nothing", M.agent_from_state(nil), nil)
eq("a last line without a newline still counts",
  M.agent_from_state("agent=pi"), "pi")

-- new_tab_argv: the tab's eight positional words
--
-- The tab runs a POSIX sh wrapper, and everything the flow knows reaches it as
-- a positional parameter --
--
--   sh -c SCRIPT sh <branch> <vcs> <name> <ref> <remote> <path> <mode> <agent> [args] <prompt>
--
-- so argv[4] is $0 and the words start at argv[5]: the branch, the vcs, the
-- sanitized name, the ref the branch starts from, the remote that ref lives on,
-- the directory the checkout is made at, the mode, and the agent. All of it was
-- decided before the tab was made: an empty ref is the base checkout's HEAD, an
-- empty remote is nothing to fetch, and the directory is never empty -- this is
-- where a caller that names none is refused.
local function tab_argv(args)
  local merged = { vcs = "git", name = "feat-x1", path = "/w/proj/feat-x1" }
  for key, value in pairs(args or {}) do merged[key] = value end
  return M.new_tab_argv("proj", merged)
end

do
  local answered = tab_argv({ branch = "feat/x1", base = "origin/main",
    base_remote = "origin", create = true })
  eq("the branch is the first positional word", answered[5], "feat/x1")
  eq("the vcs is the second positional word", answered[6], "git")
  eq("the sanitized name is the third positional word", answered[7], "feat-x1")
  eq("the ref is the fourth positional word", answered[8], "origin/main")
  eq("the ref's remote rides beside it", answered[9], "origin")
  eq("the directory is the sixth positional word", answered[10], "/w/proj/feat-x1")
  eq("a create is the seventh positional word", answered[11], "create")
  -- The configured no-bead prompt is empty by default, and an empty prompt is
  -- nothing to say rather than an empty word: the argv ends after the agent.
  eq("an empty prompt is no prompt word", #answered, 12)
  eq("the agent is the last word when there is nothing to say", answered[12], "pi")

  -- No ref the question answered is the base checkout's HEAD, which is an empty
  -- word rather than a made-up name, and no remote is nothing to fetch.
  local head = tab_argv({ branch = "feat/x1", create = true })
  eq("no ref is an empty word", head[8], "")
  eq("no ref carries no remote", head[9], "")
  eq("a ref that is not a string is no ref",
    tab_argv({ branch = "feat/x1", base = false })[8], "")
  eq("a base_remote that is not a string is no remote to fetch",
    tab_argv({ branch = "feat/x1", base = "@", base_remote = false })[9], "")

  -- The mode is the flow's decision, taken before the tab: a branch nobody has
  -- made yet is created, and a branch that is already there is attached.
  eq("anything but a create is an attach",
    tab_argv({ branch = "feat/x1" })[11], "attach")
  eq("a create is said out loud",
    tab_argv({ branch = "feat/x1", create = true })[11], "create")

  -- The vcs, the name and the directory are the three words the wrapper cannot
  -- derive. A caller that leaves one out is refused here, where the message can
  -- still say which argument is wrong, rather than in a pane a person is
  -- reading.
  eq("a tab with no vcs is refused", pcall(M.new_tab_argv, "proj",
    { branch = "feat/x1", name = "feat-x1", path = "/w/proj/feat-x1" }), false)
  eq("a tab with a vcs that is neither is refused", pcall(M.new_tab_argv, "proj",
    { branch = "feat/x1", vcs = "hg", name = "feat-x1", path = "/w/proj/feat-x1" }), false)
  eq("a tab with no name is refused", pcall(M.new_tab_argv, "proj",
    { branch = "feat/x1", vcs = "git", path = "/w/proj/feat-x1" }), false)
  eq("a tab with no directory is refused", pcall(M.new_tab_argv, "proj",
    { branch = "feat/x1", vcs = "git", name = "feat-x1" }), false)
end

-- The prompt is the argv's last word -- unless there is nothing to say.
--
-- A blank answer is the flow saying "an agent, and nothing to say", which is
-- neither the configured templates nor an empty word: it sends no prompt
-- parameter at all, so the argv ends after the agent and its arguments. And a
-- prompt whose first byte is "-" would be read by the agent as a flag, so it
-- gains exactly one leading space in front -- here, where the argument contract
-- lives, rather than in the wrapper that only execs what it was given.
do
  local saved_args = M.options.agent_args
  M.options.agent_args = { "--mode", "plan" }

  local function prompt_argv(prompt)
    return tab_argv({ branch = "feat/x1", prompt = prompt })
  end

  -- Twelve words take the argv to the agent, two more are its own arguments,
  -- and the prompt is the one after them: so word 15 is where a prompt lands.
  eq("a prompt is the word after the agent's arguments",
    prompt_argv("plain")[15], "plain")
  eq("a prompt that does not start with a dash is untouched",
    #prompt_argv("plain"), 15)
  eq("a prompt starting with a dash gains one leading space",
    prompt_argv("-x")[15], " -x")
  eq("a prompt of a bare dash gains the same one space",
    prompt_argv("-")[15], " -")
  eq("a prompt of two dashes gains the same one space",
    prompt_argv("--")[15], " --")
  eq("the dash guard is one space, not two", #prompt_argv("--"), 15)
  eq("a quoted prompt with a template sequence stays one word",
    prompt_argv('fix "it" {{ now }}')[15], 'fix "it" {{ now }}')

  -- blank with a prompt set is the interesting case: the payload never carries
  -- both, but the picker's answer has the last word either way, so a blank
  -- answer must drop a prompt even when one was handed over.
  local blank = tab_argv({ branch = "feat/x1", prompt = "hello", blank = true })
  eq("a blank answer appends no prompt word", #blank, 14)
  eq("a blank answer puts no word after the agent's arguments",
    { blank[13], blank[14] }, { "--mode", "plan" })
  eq("a blank answer is not an empty prompt word", blank[15], nil)

  M.options.agent_args = saved_args
end

-- The answer is data, never program text: a prompt with spaces, quotes, a
-- $(...) and a newline, and a branch with a slash, each arrive as one argument,
-- and none of it appears in the script the shell parses. A bead title can carry
-- a newline, and a newline is the one character that would split a value into
-- two commands if it were pasted into a program.
do
  local saved_prompt, saved_args = M.options.bead_prompt, M.options.agent_args
  M.options.bead_prompt = 'work on {branch}: "don\'t" $(id)\nsecond line; {id}'
  M.options.agent_args = { "--thinking", "high" }
  local prompt = 'work on bug/58h: "don\'t" $(id)\nsecond line; pmm-iris-58h'
  local argv = tab_argv({ branch = "bug/58h", bead = "pmm-iris-58h" })

  eq("sh is told what $0 is", argv[4], "sh")
  eq("the branch is one argument", argv[5], "bug/58h")
  eq("the agent's arguments and the prompt are arguments too",
    { argv[12], argv[13], argv[14], argv[15] }, { "pi", "--thinking", "high", prompt })
  eq("the prompt keeps its newline", argv[15]:match("\n(.*)$"), "second line; pmm-iris-58h")
  eq("the number of arguments is the number of values", #argv, 15)
  eq("the branch is not pasted into the program text", argv[3]:find("bug/58h", 1, true), nil)
  eq("the prompt is not pasted into the program text", argv[3]:find(prompt, 1, true), nil)
  eq("the prompt's second line is not in the program text",
    argv[3]:find("second line", 1, true), nil)

  M.options.bead_prompt, M.options.agent_args = saved_prompt, saved_args
end

-- What the templates say, with no agent arguments in the way: an answer given
-- as the empty string is "nothing said", exactly as blank is, and the templates
-- are what the plugin says when nobody said anything at all.
do
  local saved_args = M.options.agent_args
  M.options.agent_args = {}

  eq("an empty answer is no prompt word",
    #tab_argv({ branch = "feat/x1", prompt = "" }), 12)
  eq("the bead's template is sent when the question was never asked",
    tab_argv({ branch = "feat/x1", bead = "p-1" })[13],
    "/brainstorming for bead p-1")
  -- no_bead_prompt's default is the empty string, so a flow with no bead and no
  -- answer sends the agent no prompt word rather than an empty one.
  eq("the no-bead template is empty by default, so nothing is sent",
    #tab_argv({ branch = "feat/x1", bead = "" }), 12)
  eq("a configured no-bead prompt is still sent",
    (function()
      local no_bead = M.options.no_bead_prompt
      M.options.no_bead_prompt = "/brainstorming"
      local argv = tab_argv({ branch = "feat/x1", bead = "" })
      M.options.no_bead_prompt = no_bead
      return argv[13]
    end)(),
    "/brainstorming")

  M.options.agent_args = saved_args
end

-- The create itself is not asserted here: test/wrapper_test.sh runs the tab's
-- wrapper with a stand-in `git` and a stand-in `jj`, and reads the words each
-- one was given. This file owns the parameter list those words come from.

if fails > 0 then os.exit(1) end
print("ok " .. count .. " assertions")
