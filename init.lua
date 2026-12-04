-- rex-config: start new work from a bead (ctrl+space>n).
--
-- This module is loaded by the stock `lua` interpreter in the tests as well as
-- by Rex, so nothing at load time may touch the `rex` global (or any other
-- global). Pure helpers live at the top; the Rex-facing setup() and actions
-- call rex.* only inside their function bodies.
--
-- The flow asks its six questions with rex.ui.input and rex.ui.pick, which
-- pause the action's run until they are answered. That only works inside a
-- run: never under pcall, never at a script's top level. So the entry point is
-- the action, and rex do -e cannot drive it.
local M = { version = "0.1.0" }

-- Replace every {key} placeholder with vars[key]; an unknown key renders as the
-- empty string and everything outside a placeholder is left alone.
function M.render_prompt(template, vars)
  vars = vars or {}
  return (template:gsub("{(%w+)}", function(key)
    local value = vars[key]
    if value == nil then
      return ""
    end
    return tostring(value)
  end))
end

-- `<project root>/.git`, as produced by `git rev-parse --path-format=absolute
-- --git-common-dir` (with or without a trailing slash): the project root is its
-- parent and the project name the basename of that root. The plain form of that
-- command prints a path relative to the worktree (".git"), which names no
-- project at all, so a relative input returns nil instead of empty strings --
-- callers must ask git for the absolute form and handle nil.
function M.project_from_common_dir(common_dir)
  if type(common_dir) ~= "string" then
    return nil
  end
  local dir = common_dir:gsub("/+$", "")
  if not dir:match("^/") then
    return nil
  end
  local root = dir:match("^(.*)/[^/]+$")
  if root == nil then
    return nil
  end
  local name = root:match("([^/]+)$")
  if name == nil then
    return nil
  end
  return { root = root, name = name }
end

-- git's worktree listing, as `git worktree list --porcelain` prints it: records
-- are separated by a blank line, each record opens with `worktree <path>`, a
-- record whose checkout is bare carries a line that is exactly `bare`, and a
-- record whose branch is a local one carries `branch refs/heads/<name>`. This
-- is the format rather than JSON because every git this flow supports prints
-- it, and it is a read the flow already knows how to run.
--
-- `branch` is nil for a record that names no local branch -- a detached
-- checkout, or a jj workspace, which git lists as detached -- because the
-- directory is the only name such a checkout answers to.
function M.parse_worktrees(text)
  local worktrees = {}
  local current
  local listing = tostring(text or "") .. "\n"
  for raw in listing:gmatch("([^\n]*)\n") do
    local line = raw:gsub("\r$", "")
    local path = line:match("^worktree (.*)$")
    if path ~= nil then
      current = { path = path, bare = false }
      worktrees[#worktrees + 1] = current
    elseif line == "bare" and current ~= nil then
      current.bare = true
    elseif line == "" then
      current = nil
    else
      local branch = line:match("^branch refs/heads/(.+)$")
      if branch ~= nil and current ~= nil then
        current.branch = branch
      end
    end
  end
  return worktrees
end

-- The floor each probe has to meet. An older tool answers like a tool that
-- does not know a command, and the answer would be read as "not this VCS".
--
-- git's is 2.31 rather than the 2.28 the vendored contract names: the flow reads
-- `git rev-parse --path-format=absolute --git-common-dir`, and --path-format
-- arrived in 2.31. Every other git command here runs on an older git; this one
-- word is what raises the floor.
local JJ_FLOOR = "0.47"
local GIT_FLOOR = "2.31"

-- The root a probe answered with, or nil when it did not name one: the first
-- line of stdout, trimmed, which is what `jj workspace root` and `git
-- rev-parse --show-toplevel` each print.
local function probe_root(result)
  if type(result) ~= "table" or result.code ~= 0 then
    return nil
  end
  local line = tostring(result.stdout or ""):match("^([^\n]*)") or ""
  line = line:gsub("%s+$", "")
  if line == "" then
    return nil
  end
  return line
end

-- The message for a probe that did not answer, or nil when it did: 127 is a
-- program that is not installed and 124 is one that hung. Neither is a VCS
-- saying this is not its checkout, and reading it as one would let a missing
-- jj look like a plain git repository and send the flow off to mutate the
-- wrong thing.
--
-- The two get different remedies on purpose: a program that is not there is
-- met by installing one, and no version of it makes a probe that hung answer.
local function probe_refusal(binary, result, floor)
  if type(result) ~= "table" then
    return nil
  end
  if result.code == 124 then
    return binary .. " did not answer (exit 124); the probe timed out"
  end
  if result.code ~= 127 then
    return nil
  end
  return binary .. " did not run (exit 127); " .. binary .. " " .. floor
    .. " or newer is required"
end

-- Which VCS owns the directory the two probes were run in: the probe results
-- are `jj workspace root` and `git rev-parse --show-toplevel`, each a
-- { code, stdout } table. jj answers in a colocated checkout as well as a
-- plain one, so jj wins the tie: it is the tool that owns the changes there,
-- and a git verb never mutates a jj checkout.
function M.vcs_state(jj, git)
  local jj_root = probe_root(jj)
  local git_root = probe_root(git)
  -- jj answered: the directory is a jj workspace whatever git made of it. A
  -- jj that answers 0 and prints no root is still not a plain git checkout,
  -- so that is a refusal rather than a fall-through.
  if type(jj) == "table" and jj.code == 0 then
    if jj_root == nil then
      -- jj ran and exited 0, so no floor and no install is the remedy here: it
      -- answered about a directory and named nothing, and asking it the same
      -- question by hand is what shows what it really said.
      return nil, "jj answered but named no workspace root, so this directory's VCS"
        .. " cannot be decided; run jj workspace root in it to see what jj answers"
    end
    return { vcs = "jj", root = jj_root }
  end
  local refusal = probe_refusal("jj", jj, JJ_FLOOR)
  if refusal ~= nil then
    return nil, refusal
  end
  if git_root ~= nil then
    return { vcs = "git", root = git_root }
  end
  refusal = probe_refusal("git", git, GIT_FLOOR)
  if refusal ~= nil then
    return nil, refusal
  end
  return nil, "this directory is neither a git worktree nor a jj workspace: neither probe"
    .. " named a checked-out root. Start the flow from inside a git worktree or a jj"
    .. " workspace."
end

-- The directory the repository's worktrees hang off, given the listing and the
-- checkout that was probed. git prints the primary checkout first whatever
-- directory it is asked from, so the first record is the base whenever it is not
-- the directory that was probed: in the wrapper layout a person is usually in a
-- worktree, and the base is the wrapper beside it. Asked from the primary itself
-- -- a bare wrapper, or a colocated jj wrapper with jj's own workspace at the
-- root -- the answer is that directory: the records under it are the checkouts it
-- holds and not the base they hang off, so a record at <root>/main does not make
-- that the base.
--
-- `root` is the caller's, and nothing here resolves it: at a bare wrapper root
-- git has no working tree to name, so project_for takes the root from the
-- listing's own first record there instead of from the toplevel probe.
function M.base_dir(worktrees, root)
  local first = type(worktrees) == "table" and worktrees[1] or nil
  local primary = type(first) == "table" and first.path or nil
  if primary ~= nil and primary ~= root then
    return primary
  end
  return root
end

-- Where the project's main checkout is: a bare base is a wrapper that holds
-- only .git, so its checkout is the worktree named main beside it, and any
-- other base is a checkout itself.
--
-- The discriminator is the LISTING's first record, not the base alone: a listing
-- whose first record is the bare root short-circuits to <base>/main, because
-- nothing is checked out at a bare root and main is the checkout beside it.
-- Every other shape is answered by the loop below, which looks for a record AT
-- <base>/main: a base that is a working tree is itself, unless a checkout named
-- main sits below it, and then that checkout is where the flow works. That
-- loop is what still answers for a wrapper built before the bare root replaced
-- it (jj's `default` workspace holding the clone's files at the wrapper root),
-- and it is also what answers for a plain repository that happens to hold a
-- worktree called main. Taking <base>/main there is what puts a new directory
-- INSIDE the wrapper rather than beside it, which is where the wrapper layout
-- puts every checkout it holds.
function M.main_dir(worktrees, base)
  local first = type(worktrees) == "table" and worktrees[1] or nil
  local beside = tostring(base) .. "/main"
  if type(first) == "table" and first.bare then
    return beside
  end
  for _, record in ipairs(type(worktrees) == "table" and worktrees or {}) do
    if type(record) == "table" and record.path == beside then
      return beside
    end
  end
  return base
end

-- Where a new checkout called `name` goes: beside the main checkout, since a
-- worktree created at <main>/../<name> is a sibling of the one a person works
-- in. The name is a branch, so it becomes a directory by the same rule every
-- other name in this flow does.
--
-- Nil when `main` holds no directory part to sit beside -- empty, a single
-- segment like `main`, or a path with a trailing slash -- because a made-up
-- path would hand the create step a directory nobody chose, and the caller has
-- a question to ask instead. This is a pattern match and nothing more: it never
-- asks the filesystem whether `main` is there, so a `main` that does not exist
-- names a sibling path all the same.
function M.workspace_dir(main, name)
  local parent = tostring(main or ""):match("^(.*)/[^/]+$")
  if parent == nil then
    return nil
  end
  return parent .. "/" .. M.sanitize_branch(name)
end

-- The session whose label is exactly the project's name. The label is the only
-- key: a session called pmm-iris-2 belongs to something else, and adopting it
-- would put the tab in the wrong place.
function M.session_for(sessions, project)
  for _, session in ipairs(type(sessions) == "table" and sessions or {}) do
    if type(session) == "table" and session.label == project
      and type(session.session_id) == "string" then
      return session.session_id
    end
  end
  return nil
end

-- The window labelled `label`, exactly: a tab is named after a branch, so a
-- near match is a different branch.
function M.find_tab(windows, label)
  for _, window in ipairs(type(windows) == "table" and windows or {}) do
    if type(window) == "table" and window.label == label
      and type(window.window_id) == "string" then
      return window.window_id
    end
  end
  return nil
end

-- new-work.sh's rows, split into fields. Every verb that prints rows prints
-- them tab-separated, one row per line, and no field carries a tab of its own:
-- the script flattens what it reads. An empty line is nothing at all, which is
-- what an empty listing prints.
function M.parse_rows(text)
  local rows = {}
  -- The listing is hoisted into a local first: a gmatch called on a
  -- concatenation whose left operand is itself a call --
  -- `(tostring(x) .. "\n"):gmatch(..)` -- panics Rex's own Lua with
  -- "invalid memory address or nil pointer dereference", which no pcall
  -- catches. Hoisting is the fix; stock Lua never shows the difference,
  -- so this is invisible to the test suite and visible only in Rex.
  local listing = tostring(text or "") .. "\n"
  for raw in listing:gmatch("([^\n]*)\n") do
    local line = raw:gsub("\r$", "")
    if line ~= "" then
      local fields = {}
      for field in (line .. "\t"):gmatch("([^\t]*)\t") do
        fields[#fields + 1] = field
      end
      rows[#rows + 1] = fields
    end
  end
  return rows
end

-- `new-work.sh beads` rows as records: the id, the title, the issue type and
-- the priority. The priority is empty for a bead bd gave none to.
function M.bead_rows(text)
  local rows = {}
  for _, fields in ipairs(M.parse_rows(text)) do
    rows[#rows + 1] = {
      id = fields[1] or "",
      title = fields[2] or "",
      issue_type = fields[3] or "",
      priority = fields[4] or "",
    }
  end
  return rows
end

-- `new-work.sh bases` rows as records: the ref a new branch can start from,
-- and the remote that ref lives on, empty when it is local. new-work.sh prints
-- no row without a ref, so every record here names one.
function M.base_rows(text)
  local rows = {}
  for _, fields in ipairs(M.parse_rows(text)) do
    rows[#rows + 1] = { ref = fields[1] or "", remote = fields[2] or "" }
  end
  return rows
end

-- The rows that are answers rather than data, so their ids can never collide
-- with one: a NUL is not a character a bead id, a branch or an agent name can
-- hold. (This is the trick rex-projects uses for its "new worktree" rows.)
M.NO_BEAD = "\0none"
M.NO_AGENT = "\0none"

-- The icon a bead's row carries, by issue type: names rex.ui.pick knows.
local BEAD_ICON = {
  epic = "package", feature = "star", bug = "branch", chore = "gear",
  spike = "code", decision = "tag",
}

-- The bead question's items: one per ready bead, then the row that says the
-- flow can go on with a branch and an agent and no bead. With nothing ready the
-- list is that row alone -- the pick still opens, because a branch and an agent
-- is work this can start -- and M.bead_question_title says why.
function M.bead_items(rows)
  local items = {}
  for _, row in ipairs(rows or {}) do
    local item = {
      id = row.id,
      title = row.title,
      subtitle = row.id .. (row.issue_type ~= "" and (" · " .. row.issue_type) or ""),
      icon = BEAD_ICON[row.issue_type] or "document",
    }
    -- A missing priority is not P0 and not a rank of its own: it is nothing to
    -- say, so the detail line stays empty rather than inventing one.
    if row.priority ~= "" then
      item.detail = "P" .. row.priority
    end
    items[#items + 1] = item
  end
  items[#items + 1] = {
    id = M.NO_BEAD,
    title = "No bead: a branch and an agent only",
    icon = "plus",
  }
  return items
end

-- What the bead question is called. The one row a project with nothing ready
-- has is the no-bead row, so the title is where the empty listing is said out
-- loud -- the pick cannot say it any other way.
function M.bead_question_title(project, rows)
  if #(rows or {}) == 0 then
    return "no ready beads in " .. tostring(project)
  end
  return "Bead for " .. tostring(project)
end

-- The base question's items, in new-work.sh's order: the first row is the
-- answer the question opens on. A row without a ref names nothing to start
-- from, so it is left out rather than offered as an answer.
function M.base_items(rows)
  local items = {}
  for _, row in ipairs(rows or {}) do
    if row.ref ~= "" then
      items[#items + 1] = {
        id = row.ref,
        title = row.ref,
        subtitle = row.remote ~= "" and ("on " .. row.remote) or "",
        icon = "branch",
      }
    end
  end
  return items
end

-- What the row that starts no agent is called. It is the value the remembered
-- "none" arrives as, so the two can never drift apart.
local NO_AGENT_TITLE = "(none)"

-- The agent question's items: the configured names in order, then the row that
-- starts none. A configured name may not be empty (setup refuses one), so the
-- row that starts nothing is the only empty answer there is.
function M.agent_items(names)
  local items = {}
  for _, name in ipairs(names or {}) do
    if name ~= "" then
      items[#items + 1] = { id = name, title = name, icon = "gear" }
    end
  end
  items[#items + 1] = {
    id = M.NO_AGENT,
    title = NO_AGENT_TITLE,
    subtitle = "a worktree and a shell, no agent",
    icon = "terminal",
  }
  return items
end

-- The word lists a branch with no bead is named from, so the name reads as a
-- name rather than as a number: feat/quiet-otter. Two dozen of each is plenty:
-- the name is a placeholder to type over.
local BRANCH_ADJECTIVES = {
  "amber", "bold", "brave", "bright", "calm", "clever", "crisp", "eager",
  "faint", "gentle", "grand", "hollow", "keen", "lucky", "mellow", "nimble",
  "plain", "quiet", "rapid", "sharp", "silent", "steady", "vivid", "warm",
}
local BRANCH_NOUNS = {
  "badger", "beacon", "cedar", "comet", "crane", "delta", "ember", "falcon",
  "ferry", "glade", "harbor", "heron", "lantern", "linnet", "marlin", "meadow",
  "otter", "pebble", "pilot", "quartz", "sparrow", "summit", "thistle", "willow",
}

local random_seeded = false

-- A branch name for a flow with no bead to take one from. PICK is how a test
-- makes it predictable: handed a list length it returns an index into it. The
-- generator is seeded once, on first use, so two presses in the same second
-- still get one name each.
function M.random_branch_name(pick)
  if pick == nil then
    if not random_seeded then
      random_seeded = true
      if math.randomseed ~= nil and os ~= nil and os.time ~= nil then
        math.randomseed(os.time())
      end
    end
    pick = math.random
  end
  return "feat/" .. BRANCH_ADJECTIVES[pick(#BRANCH_ADJECTIVES)] .. "-"
    .. BRANCH_NOUNS[pick(#BRANCH_NOUNS)]
end

-- The directory name a branch becomes: a branch is not a path, so every
-- separator becomes a dash. It is what the worktree question opens on, and it
-- is the name the tab's argv carries once the answer is taken -- the token
-- between the vcs and the path -- so the wrapper registers the checkout under
-- the name a human saw rather than re-deriving it.
function M.sanitize_branch(branch)
  return (tostring(branch or ""):gsub("[/\\:]", "-"))
end

-- Why this is not a worktree name, or nil when it is one. A worktree name is
-- the last segment of the directory the checkout is made at, so it is a
-- directory name and nothing else: a separator would put the checkout where
-- nobody named, and "." or ".." would put it on top of an existing directory.
function M.worktree_problem(name)
  if name:find("[/\\]") ~= nil then
    return "a worktree name is a name, not a path: " .. name
  end
  if name == "." or name == ".." then
    return "a worktree name cannot be " .. name
  end
  return nil
end

-- The directory name `name` becomes, or nil and the message that refuses it.
--
-- `name` is the name the checkout would be made under: the branch, or the
-- worktree answer when there is one. `taken` is what the project already has
-- beside its main checkout, as records of the form
--
--   { name = <the branch, or the directory when nothing names a branch there>,
--     dir = <the directory it really lives in>, is_branch = <true for a branch>,
--     primary = <true when it is the main checkout itself> }
--
-- Two things are refused, and they are different things. A name is already
-- checked out when it is a branch that lives beside this checkout: the person
-- wants that checkout, not a second one. And a name becomes a directory, so a
-- name whose directory is one a checkout already lives in cannot be made --
-- `feat/x` in `feat-x` and a request for `feat-x` are one directory and two
-- names, and the message says both of them and where the first really lives.
--
-- Neither refusal reads a tool's reply halfway through: the names and the
-- directories are known before anything is created.
function M.worktree_name(name, taken)
  local wanted = M.sanitize_branch(name)
  if wanted == "" then
    return nil, "a worktree name becomes a directory, and this one is empty; type a name"
      .. " or keep the branch's own"
  end
  for _, used in ipairs(taken or {}) do
    local other = tostring(used.name or "")
    local dir = tostring(used.dir or wanted)
    if used.is_branch == true and other == tostring(name) then
      -- The checkout is beside main only when it is not main: a project whose
      -- own branch is checked out in its primary checkout would otherwise read
      -- "checked out at main beside the main checkout".
      local where = " at " .. dir .. " beside the main checkout"
      if used.primary == true then
        where = " at the main checkout itself"
      end
      return nil, other .. " is already checked out" .. where
        .. "; open that checkout instead of making a second one"
    end
    if dir == wanted then
      local remedy = "so no worktree was made; give this work a name of its own"
      if other ~= tostring(name) then
        return nil, other .. " already has the checkout directory " .. dir
          .. " beside the main checkout, and " .. tostring(name) .. " would be that"
          .. " same directory, " .. remedy
      end
      -- The main checkout is not beside itself: a jj workspace listed as main is
      -- the primary, and its own directory is no sibling of it.
      if used.primary == true then
        return nil, "the directory " .. dir .. " is the main checkout itself, and it is"
          .. " already a checkout; " .. remedy
      end
      return nil, "the directory " .. dir .. " beside the main checkout is already a"
        .. " checkout, " .. remedy
    end
  end
  return wanted
end

-- Whether a probe's reply says the name it was asked about is already a branch.
-- Both probes answer a name that exists with something on stdout and a name
-- nobody has with nothing there, and their exit codes say the opposite of each
-- other for the same answer: `git rev-parse --verify --quiet` exits 1 when the
-- ref is not there, while `jj bookmark list` exits 0 having printed nothing but
-- a warning on stderr. So the answer is what came out on stdout, never the
-- status.
--
-- A reply that is not there at all -- rex.exec could not start the shell -- and a
-- reply that failed (a shell with no git answers 127) are neither a yes nor a no:
-- both read as "not taken", so the caller creates, and a create that cannot work
-- fails in the pane with the tool's own line about it, which is a better message
-- than a guess made here.
function M.name_taken(reply)
  if type(reply) ~= "table" or reply.code ~= 0 then
    return false
  end
  return tostring(reply.stdout or ""):match("%S") ~= nil
end

-- Where this host keeps what it remembers between launches, from the two
-- variables that decide it: $XDG_STATE_HOME when it is absolute -- the spec says
-- a relative one means unset -- and $HOME/.local/state otherwise. With neither
-- set there is no per-user place to name, so the walk lands on /.local/state,
-- which is nobody's home and whose write fails into the same silence as every
-- other state this flow cannot keep: a memory lost, never a launch.
function M.state_dir_for(xdg_state_home, home)
  local base
  if type(xdg_state_home) == "string" and xdg_state_home:sub(1, 1) == "/" then
    base = xdg_state_home
  else
    base = tostring(home or "") .. "/.local/state"
  end
  return base .. "/rex-config"
end

-- The one file in it, which holds one `agent=<name>` line.
function M.state_file_for(xdg_state_home, home)
  return M.state_dir_for(xdg_state_home, home) .. "/state"
end

-- The agent a state file remembers: the value of its first `agent=` line, which
-- is the empty string for a remembered "none" and nil for a file that says
-- nothing about it. One key, written whole, and read back the way the old float
-- wrote it -- so a file left behind by an older install still reads, and every
-- way the file can be wrong is "nothing remembered" rather than an error.
function M.agent_from_state(text)
  -- Hoisted for the same reason as M.parse_rows above.
  local listing = tostring(text or "") .. "\n"
  for line in listing:gmatch("([^\n]*)\n") do
    local name = line:match("^agent=(.*)$")
    if name ~= nil then
      return name
    end
  end
  return nil
end

-- A file beside this module, so new-work.sh is found wherever the plugin was
-- cloned to (normally ~/.config/rex/rex-config), nothing to configure.
local function beside_module(name)
  local source = (debug.getinfo(1, "S") or {}).source or ""
  local dir = source:gsub("^@", ""):match("^(.*)[/\\][^/\\]+$")
  if dir == nil then
    return name
  end
  return dir .. "/" .. name
end

-- The settings setup() merges a caller's table into.
M.options = {
  agent = "pi",
  agent_args = {},
  -- The list the agent question offers. Unset -- nil rather than left out, so
  -- it reads as a default -- means the one agent above. The question always
  -- adds its own (none) row after these, so "none" is never a name to configure.
  agents = nil,
  bead_prompt = "/brainstorming for bead {id}",
  -- A branch with no bead usually wants nothing said, so the default says
  -- nothing: the prompt question opens empty, and an accepted empty field means
  -- the agent starts bare.
  no_bead_prompt = "",
  -- The base a new branch starts from when nobody answered for this tab. Unset
  -- -- nil rather than a value, so it reads as a default -- is auto-detect: the
  -- base question opens on the one this project's own default puts first. A
  -- string is that question's opening answer, and anything else is auto-detect
  -- too: there is no "let the tool choose" answer left to configure.
  base = nil,
  script = beside_module("new-work.sh"),
}

-- The program the new tab runs, as POSIX sh (the tab gets it through
-- `sh -c`, see new_tab_argv below for the parameters). It exists because the
-- pane has to outlive the agent: make the checkout, run the agent in it, then
-- leave a login shell there, so the create's output and the agent's last lines
-- stay readable above a prompt that works. Exiting that shell closes the tab.
--
-- Every value the flow knows arrives as a positional parameter, so no branch,
-- ref, remote, path, agent name or prompt is ever written into this text: a
-- branch with a slash, a prompt with quotes and an agent name with a space each
-- stay one argument, because the shell hands them over as they were. Nothing
-- here is bash -- it runs on whatever `sh` the machine has.
M.new_tab_script = [==[
# $1 = branch, $2 = git or jj, $3 = the sanitized directory name (the jj
# workspace's name), $4 = the ref the branch starts from -- empty when the base
# checkout's HEAD is meant -- $5 = the remote that ref lives on (empty when there
# is nothing to fetch), $6 = the directory the checkout is made at or attached
# into, $7 = create or attach, then the agent and the arguments it is started
# with, the prompt last. An empty agent is an answer -- the agent question's
# "(none)" -- and the pane then goes straight to a login shell, with the prompt
# said out loud instead of dropped.

# A login shell is this program's last act, and every path below ends here: it is
# what keeps the pane alive once the agent is gone, with the output above it still
# readable, and exiting it is what closes the tab. A $SHELL naming a program that
# is not installed would leave the pane dead with exit 127, so the plain sh is the
# fallback.
leave_shell() {
  if [ -n "${SHELL:-}" ] && command -v "$SHELL" >/dev/null 2>&1; then
    exec "$SHELL" -l
  fi
  exec /bin/sh -l
}

# Seven values come before the agent, and a `shift` past the end of a short list
# is fatal in a non-interactive shell -- dash exits outright -- which would leave
# the pane with nothing in it. So a broken caller is answered with a shell too,
# and the message names all eight words the tab is built from.
if [ "$#" -lt 8 ]; then
  printf 'rex-config: the tab needs branch, vcs, name, ref, remote, path, mode and agent\n' >&2
  leave_shell
fi

branch=$1
vcs=$2
# The sanitized directory name. Nothing in the git path below needs it; it is
# here because a jj workspace is registered under the name a human sees, and the
# wrapper must never re-derive it from the branch.
name=$3
ref=$4
remote=$5
path=$6
mode=$7
# The agent is $1 from here on, with its own arguments behind it and the prompt
# last -- which is what the run at the bottom execs.
shift 7

# A fetch in a pane nobody can type into must never stop on a credential prompt:
# it would hang there invisibly. So git's terminal prompt is turned off before
# anything below can reach the network.
export GIT_TERMINAL_PROMPT=0

# The agent word, which may be empty: the agent question's "(none)" is an answer,
# and the pane then goes straight to the shell. The guard above is what makes it
# safe to read here -- the word may be empty, but it is always there.
agent=$1
# Named once so the messages below can name what is not started even when no
# agent was asked for: "not starting " is not a sentence.
what=${agent:-an agent}

# The directory is the caller's, decided before anything was created, so nothing
# is read back out of a tool's reply. Both ways it can be wrong are refused here,
# before anything is created: an empty one leaves nothing to make, and one that
# already exists is a stale directory or a name that is taken, where creating on
# top of it would put the agent in work nobody named.
if [ -z "$path" ]; then
  printf 'rex-config: %s was not created: the tab was given no directory for it; not starting %s\n' \
    "$branch" "$what" >&2
  leave_shell
fi
if [ -e "$path" ]; then
  printf 'rex-config: %s already exists, so %s was not created there; not starting %s\n' \
    "$path" "$branch" "$what" >&2
  leave_shell
fi

# Every step below mutates VCS state, and in a jj checkout that is jj's to do:
# `git fetch` and `git worktree add` in a jj checkout are the corruption this
# flow exists to avoid. So the jj path below is jj's own commands and never
# git's, and a vcs that is neither is refused by name before any of the steps
# runs, rather than served by git's. The command a create failure names is the
# one this vcs has.
case $vcs in
  git) create_step="git worktree add" ;;
  jj) create_step="jj workspace add" ;;
  *)
    printf 'rex-config: creating a checkout for %s in a %s checkout is not in this tab yet; %s was not created\n' \
      "$branch" "$vcs" "$branch" >&2
    leave_shell
    ;;
esac

# A mode that is neither create nor attach is a caller bug, refused here beside
# the path guards above, before the fetch: an attach on a word nobody defined
# would put a branch in a directory nobody asked for, and there is nothing to
# learn about that from the network.
case $mode in
  create|attach) ;;
  *)
    printf 'rex-config: %s is not create or attach; %s was not created\n' \
      "$mode" "$branch" >&2
    leave_shell
    ;;
esac

# A ref that lives on a remote is fetched before the create, so a new branch
# starts from what the remote has now rather than from whatever this machine saw
# last. The remote is the question's answer and is never derived from the ref's
# shape; an empty one means the ref is local, so there is nothing to fetch.
#
# The fetch is bounded by timeout or gtimeout when the machine has one, and by
# nothing otherwise: the exported guard is what really prevents the invisible
# credential prompt, and a slow network is worth waiting out in a pane somebody
# asked for. Its stdin is /dev/null as well, so nothing can read from the pane.
#
# git's or jj's own last words are dropped: the line below says what failed and
# what happens next, and a failed fetch is not the reason to fill the pane.
fetch_remote() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 30 "$@" </dev/null >/dev/null 2>&1
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout 30 "$@" </dev/null >/dev/null 2>&1
  else
    "$@" </dev/null >/dev/null 2>&1
  fi
}

# What the fetch is belongs to the vcs the flow detected: git fetches the remote
# it was given, while a jj checkout fetches through `jj git fetch --remote`, so no
# git process of this wrapper's ever opens that repository. Neither fetch is
# fatal; see below.
fetch_base() {
  if [ "$vcs" = jj ]; then
    fetch_remote jj git fetch --remote "$remote"
  else
    fetch_remote git fetch --quiet "$remote"
  fi
}

# The checkout, made by the vcs the flow detected, at the path the caller chose:
# nothing is read back out of a reply.
#
# git: `worktree add -b <branch> <path> <ref>` names the ref with the branch and
# checks it out, and `worktree add <path> <branch>` attaches a branch that
# already exists.
#
# jj: `workspace add --colocate --name <name> <path> -r <ref>` is one command for
# both modes -- a second working copy of the same repo, registered under the
# sanitized name a human sees rather than under the branch, whose working copy is
# a fresh empty commit on top of the ref. Naming the branch is the step after it,
# because only a create names one.
#
# The ref is sent only when there is one: an empty word would ask for a revision
# nobody named, while the base checkout's HEAD is what starts the work when the
# question named nothing.
create_worktree() {
  if [ "$vcs" = jj ]; then
    if [ -n "$ref" ]; then
      jj workspace add --colocate --name "$name" "$path" -r "$ref"
    else
      jj workspace add --colocate --name "$name" "$path"
    fi
    return
  fi
  case $mode in
    create)
      if [ -n "$ref" ]; then
        git worktree add -b "$branch" "$path" "$ref"
      else
        git worktree add -b "$branch" "$path"
      fi
      ;;
    attach) git worktree add "$path" "$branch" ;;
  esac
}

# Naming the branch in a jj workspace is a step of its own, because the workspace
# is not enough: its working copy is a fresh empty commit on top of the ref, so
# nothing in it carries the branch's name yet. `jj bookmark create <branch> -r @`
# run inside it is what names that commit.
#
# It runs in a subshell, so this program stays in the tab's directory until the cd
# below. A cd that fails exits 99, a number jj itself does not use, so the caller
# can tell "there is no workspace to enter" from "jj said no" and name the right
# one.
name_branch() {
  ( cd -- "$path" || exit 99; jj bookmark create "$branch" -r @ )
}

# A fetch that fails does not cost the work: one line says the ref is as it was,
# and the create below runs from it anyway. A create with no ref of its own
# starts from the base checkout's HEAD, so that is the name the line gives the
# ref it could not freshen -- never an empty slot, which would read "starts
# from  as it is". The two words are chosen here rather than spelled inside the
# printf, because a quote inside `${ref:-...}` is parsed as one by dash.
if [ -n "$remote" ]; then
  if ! fetch_base; then
    starts=$ref
    if [ -z "$starts" ]; then
      starts="the base checkout's HEAD"
    fi
    printf 'rex-config: could not fetch %s; %s starts from %s as it is\n' \
      "$remote" "$branch" "$starts" >&2
  fi
fi

# The create's status is captured before anything else runs: the vcs has already
# said why on this pane's stderr, and the line below says which step failed --
# the command this vcs really has, not the other one's -- where, and that no
# agent starts.
create_worktree
created=$?
if [ "$created" -ne 0 ]; then
  printf 'rex-config: could not create %s at %s (%s exited %s); not starting %s\n' \
    "$branch" "$path" "$create_step" "$created" "$what" >&2
  leave_shell
fi

# The branch is named after the workspace exists, and only in a create: an attach
# was given a branch that already exists, so there is nothing to name. A failure
# here is not a lost workspace -- it is there, at the path, with the ref in it --
# so the line says so and names the one command that finishes the job.
#
# That command is `jj bookmark set`, not a second `create`: the failure this
# step really meets is a bookmark that already exists -- the branch was made
# somewhere else -- where `create` exits the same way again while `set` moves it
# to the new workspace's commit. A cd that could not enter the workspace says
# that instead, and cannot promise the workspace is there, so its remedy asks
# first.
#
# `set` is the remedy for a bookmark that exists, and it only moves forward: when
# that bookmark is AHEAD of the new workspace's `@` -- the branch was made
# somewhere else and has moved since -- a plain `set` refuses as well, and jj's
# own hint then names `--allow-backwards`. The printed remedy stays the plain
# `set` on purpose: the line a person reads has to be the command that works in
# the case this step really meets, and the one that needs `--allow-backwards` is
# jj telling its own user what to add.
if [ "$vcs" = jj ] && [ "$mode" = create ]; then
  name_branch
  named=$?
  if [ "$named" -eq 99 ]; then
    printf 'rex-config: could not enter %s to name %s; if the workspace is there, run "jj bookmark set %s -r @" in it to finish the job; not starting %s\n' \
      "$path" "$branch" "$branch" "$what" >&2
    leave_shell
  fi
  if [ "$named" -ne 0 ]; then
    printf 'rex-config: could not name %s in the workspace at %s (jj bookmark create exited %s); the workspace exists, so run "jj bookmark set %s -r @" there to finish the job; not starting %s\n' \
      "$branch" "$path" "$named" "$branch" "$what" >&2
    leave_shell
  fi
fi

# `cd --` ends the options: a path that starts with a dash is a directory like
# any other, not a flag the shell refuses.
cd -- "$path" || {
  printf 'rex-config: could not enter %s; not starting %s\n' "$path" "$what" >&2
  leave_shell
}

# No agent was asked for: the pane is the new directory and a login shell. The
# prompt is the last parameter -- whatever else came with it belonged to an agent
# that is not running -- and it has nowhere to go now, so it is printed above the
# shell rather than disappearing with the question that collected it.
if [ -z "$agent" ]; then
  prompt=
  for arg in "$@"; do
    prompt=$arg
  done
  if [ -n "$prompt" ]; then
    printf 'rex-config: no agent started; the prompt is:\n%s\n' "$prompt" >&2
  fi
  leave_shell
fi

# A ^C while the agent runs belongs to the agent: the terminal sends it to
# every process in the pane's group, so the agent dies (or handles it) -- and if
# this wrapper died with it there would be no shell left to hand over, which is
# the dead pane all over again. The wrapper therefore ignores INT for exactly
# the length of the agent's run, and the agent gets the default disposition
# back in its own child. Outside this, INT is left alone: interrupting the
# fetch above or the create itself still stops the wrapper as it did -- neither
# sits inside the window this trap opens.
trap '' INT
( trap - INT; exec "$@" )
trap - INT
leave_shell
]==]

-- The command the new tab runs: that wrapper, with everything it needs as a
-- parameter --
--
--   sh -c SCRIPT sh <branch> <vcs> <name> <ref> <remote> <path> <mode> <agent>
--                    [agent_args...] [prompt]
--
-- because a parameter is the one way a branch, a ref, a remote, a path, a
-- prompt or an agent name reaches a shell without the shell parsing it as text.
-- The prompt is the one the person typed or accepted, or -- when they never
-- answered -- the configured template. An empty agent is the agent question's
-- "(none)": the wrapper starts nothing and hands the pane to a login shell. An
-- empty ref is "the base checkout's HEAD", an empty remote is "nothing to
-- fetch", and the mode is the caller's: the flow creates the branch it just
-- named, and a caller that has a branch of its own attaches that one.
--
-- The prompt is not always there: a blank answer -- or a template that renders
-- to nothing -- sends no prompt parameter at all, so the argv ends after the
-- agent and its arguments, and a prompt whose first character is "-" travels
-- with one leading space so the agent reads a value rather than a flag.
function M.new_tab_argv(project, args)
  args = args or {}
  assert(type(args.branch) == "string" and args.branch ~= "",
    "new_tab_argv: a branch is required")
  -- The VCS is decided before the tab is made, and the wrapper dispatches on
  -- it: a value it does not know is refused in the pane, so a caller that
  -- invents a third name is refused here, where the message can still say which
  -- argument is wrong.
  assert(args.vcs == "git" or args.vcs == "jj",
    "new_tab_argv: vcs is git or jj")
  -- The sanitized directory name: what a human sees, and the name a jj
  -- workspace is registered under. The wrapper never re-implements the
  -- sanitize rule, so an empty name is a caller bug rather than a value to
  -- invent here.
  assert(type(args.name) == "string" and args.name ~= "",
    "new_tab_argv: a name is required")
  -- The directory the checkout is made at, decided before it is made -- nothing
  -- is read back out of a tool's reply. An empty path would leave the wrapper
  -- with nothing to create, so it is refused here rather than in the pane.
  assert(type(args.path) == "string" and args.path ~= "",
    "new_tab_argv: a path is required")
  -- The configured default is a program that has to exist: nobody may set an
  -- empty agent in a configuration file and quietly get no agent at all. An
  -- answer may say none, and that is the only way to say it.
  assert(type(M.options.agent) == "string" and M.options.agent ~= "",
    "new_tab_argv: an agent is required")
  local agent = M.options.agent
  if type(args.agent) == "string" then
    agent = args.agent
  end
  local prompt = ""
  if type(args.prompt) == "string" then
    -- What was answered at the prompt question beats both templates: it is an
    -- answer, where they are what the plugin says when nobody said anything. An
    -- empty answer is "nothing said", which the blank test below sends as no
    -- word at all.
    prompt = args.prompt
  elseif agent ~= "" then
    -- The templates are a prompt for an agent that is about to start, so with
    -- no agent there is nothing to deliver and nothing to say: the wrapper only
    -- prints a prompt the user really typed above the shell it leaves.
    if type(args.bead) == "string" and args.bead ~= "" then
      prompt = M.render_prompt(M.options.bead_prompt, {
        id = args.bead,
        title = args.title,
        branch = args.branch,
        project = project,
      })
    else
      prompt = M.options.no_bead_prompt
    end
  end

  -- The ref a new branch starts from, and the remote that ref lives on. The base
  -- question resolves both -- no ref is read here -- so this only carries the
  -- answer: a string is the ref, and an empty parameter is the base checkout's
  -- HEAD.
  local ref = ""
  if type(args.base) == "string" then
    ref = args.base
  end
  -- The remote rides beside the ref and is sent only when the question found the
  -- ref on one: an empty parameter is nothing to fetch, which is what keeps a
  -- local ref from costing a `git fetch` in the tab.
  local remote = ""
  if type(args.base_remote) == "string" then
    remote = args.base_remote
  end
  -- What the create is: a branch nobody has made yet is created from the ref,
  -- and a name that is already taken is attached instead. The flow decides which
  -- when it finds the name, so this carries the decision rather than making one.
  local mode = args.create == true and "create" or "attach"

  local argv = {
    "sh", "-c", M.new_tab_script,
    -- sh takes the word after the program as $0, so this is what keeps the
    -- branch in $1 rather than the program's own name.
    "sh",
    args.branch,
    args.vcs,
    args.name,
    ref,
    remote,
    args.path,
    mode,
    agent,
  }
  -- An agent's arguments are the agent's, so they travel only when one starts.
  if agent ~= "" then
    for _, arg in ipairs(M.options.agent_args or {}) do
      argv[#argv + 1] = arg
    end
  end
  -- A blank answer is "an agent, and nothing to say", and so is a template that
  -- renders to nothing: no prompt word at all, not an empty one, so the argv
  -- ends after the agent and its arguments and the agent is handed no argument
  -- nobody wrote. That is also how a cleared prompt field stays cleared.
  if args.blank == true or prompt == "" then
    return argv
  end
  -- A prompt whose first character is "-" would be read by the agent as a flag.
  -- Nothing stops a person typing one, so exactly one space goes in front: one,
  -- because the prompt is still meant to read as what was typed, and here, in
  -- the builder that owns the argument contract, rather than in the wrapper
  -- whose whole job is to exec what it was handed.
  if prompt:sub(1, 1) == "-" then
    prompt = " " .. prompt
  end
  argv[#argv + 1] = prompt
  return argv
end

local OPTION_NAMES = { "agent", "agent_args", "agents", "bead_prompt", "no_bead_prompt", "base", "script" }
local KNOWN_OPTION = {}
for _, name in ipairs(OPTION_NAMES) do
  KNOWN_OPTION[name] = true
end

-- An option that is no longer known is warned about by name, which is what
-- `bounds` -- the float's geometry -- now gets: there is no float to place.

-- Rex runs an action with its own PATH -- /usr/bin:/bin:/usr/sbin:/sbin on this
-- Mac -- which knows nothing of mise or Homebrew installs, while git, jj, jq,
-- bd and new-work.sh are on the login shell's PATH. Every one of them therefore
-- runs in that shell, which is also where mise keeps the environment its shims
-- need. Every word handed to it is quoted; see quote() below.
local function login_shell()
  local shell = os and os.getenv and os.getenv("SHELL")
  if type(shell) ~= "string" or shell == "" then
    return "/bin/sh"
  end
  return shell
end

-- Run argv, in cwd when one is given, and return rex.exec's reply: ok, code,
-- stdout and stderr. nil comes back instead, with the reason, when the program
-- could not be started at all, as when it is not on PATH.
local function run(argv, cwd)
  local options = {}
  if cwd ~= nil then
    options.cwd = cwd
  end
  local ok, reply, reason = pcall(rex.exec, argv, options)
  if not ok then
    return nil, tostring(reply)
  end
  if reply == nil then
    return nil, tostring(reason)
  end
  return reply
end

-- The same for a tool that lives on the login shell's PATH rather than Rex's.
local function run_in_shell(command, cwd)
  return run({ login_shell(), "-lc", command }, cwd)
end

-- One shell word holding `text`, quoted for a POSIX shell. A single-quoted word
-- needs nothing done to it but its own quotes escaped, so a path with a space, a
-- branch with a $ or an id with a quote reaches the command as one word and as
-- itself.
local function quote(text)
  local quoted = (tostring(text):gsub("'", "'\\''"))
  return "'" .. quoted .. "'"
end

-- new-work.sh, run the way the flow runs it: through the login shell, whose
-- PATH is what knows bd and jq, with every word quoted so no branch, path or id
-- is ever parsed as shell text. WORDS are the verb and its arguments; the script
-- comes in front of them.
local function run_script(words, cwd)
  local parts = { quote(M.options.script) }
  for _, word in ipairs(words) do
    parts[#parts + 1] = quote(word)
  end
  return run_in_shell(table.concat(parts, " "), cwd)
end

-- The first line of a program's error output, for a one-line refusal.
local function first_line(text)
  local line = tostring(text or ""):match("^([^\n]*)") or ""
  if line == "" then
    return "no error output"
  end
  return (line:gsub("\r$", ""))
end

-- rex.call answers a request that failed with nil and a message rather than by
-- raising, the way rex.exec does, so this turns both that and a raise into the
-- same two values. The method names are the ones `rex api ls` lists, and the
-- server's own methods only answer a connection attached to the session.
local function call(method, request)
  local called, reply, reason = pcall(rex.call, method, request)
  if not called then
    return nil, tostring(reply)
  end
  if reply == nil then
    return nil, tostring(reason)
  end
  return reply
end

-- The project a directory belongs to, asked with the two probes the contract
-- names: which VCS owns the directory and its root, the directory the
-- repository's checkouts hang off, the checkout main lives in, and the project's
-- name. Returns nil and a message naming the reason and the remedy when the
-- directory is not a checkout this flow can use.
--
-- `notices` carries one line per state change this call had to make, and it
-- belongs to the call that made it: converting a non-colocated jj checkout in
-- place, because every git read below needs a colocated one. A caller prints
-- them; a detection that changed nothing returns none.
--
-- `checkouts` is the listing this call read, record by record, because that is
-- the one answer to "which names does this project already use for a checkout":
-- a new directory must not be one of them, and a second read would be the same
-- read twice and another way to fail.
function M.project_for(cwd)
  -- A probe that could not start at all is not a tool saying "not my checkout":
  -- it is read as exit 127, the code a shell gives a program it does not have, so
  -- that vcs_state refuses it by name and floor rather than falling through to the
  -- other probe -- a machine with no jj must not look like a plain git repository.
  --
  -- Every driver here runs in the login shell, like the rest of this module: that
  -- is where the user's tools actually are -- Rex hands an action the minimal PATH
  -- that knows neither mise nor Homebrew, and jj lives there and not on it -- so a
  -- jj probe read on Rex's own PATH would answer "did not run" for every jj
  -- project. Every word in these command lines is a constant and the directory
  -- travels as the process's own, so no path is ever spliced into shell text.
  local jj = run_in_shell("jj workspace root", cwd) or { code = 127 }
  local git = run_in_shell("git --no-optional-locks rev-parse --show-toplevel", cwd)
    or { code = 127 }

  -- A directory the probes cannot name is not yet a refusal: the wrapper itself is
  -- one of the places this flow is started from, and it is a bare repository -- so
  -- `git rev-parse --show-toplevel` has no working tree to name there and answers
  -- as a directory that is no checkout at all. The listing below is asked about
  -- the directory that was probed in that case, and only a first record marked
  -- `bare` makes it a base: that record is what says the directory is the
  -- repository the worktrees hang off, rather than a directory that merely holds a
  -- bare repository nothing points at. No listing, or a listing that opens with
  -- something else, and the refusal stands.
  --
  -- A probe that did not run or did not answer is a refusal by name and floor, not
  -- a "no": nothing below resolves the directory on the other tool's behalf, or a
  -- machine with no jj would read as a plain git wrapper.
  --
  -- A jj that ran, exited 0 and named no root is the third way vcs_state refuses,
  -- and it is a refusal here too: the directory is a jj that said nothing about
  -- it, so the bare-root branch below must not read a listing on its behalf. Only
  -- a directory NEITHER probe named is a candidate for the wrapper's bare root --
  -- which is the answer both probes give there, each with a diagnosis of its own
  -- rather than with a silence.
  local refused = probe_refusal("jj", jj, JJ_FLOOR) ~= nil
    or probe_refusal("git", git, GIT_FLOOR) ~= nil
    or (type(jj) == "table" and jj.code == 0 and probe_root(jj) == nil)
  local state, why = M.vcs_state(jj, git)
  if state == nil and refused then
    return nil, why
  end
  local root = state ~= nil and state.root or cwd
  local bare_root = state == nil
  -- The answer both probes gave, held in a local of its own: the bare-root rule
  -- below is the one place that revises it, and it must not revise it through a
  -- synthesized state -- the colocation block above is keyed on a real state, so
  -- nothing is converted on the strength of what the checkout beside a bare root is.
  local vcs = state ~= nil and state.vcs or "git"

  local notices = {}
  -- A git that did not run (127) or did not answer (124) never saw this checkout,
  -- so converting a jj workspace on its behalf would be a change made on a guess:
  -- the listing below is what says git cannot read the checkout, and its own error
  -- is the one to surface.
  local git_blind = probe_root(git) == nil and git.code ~= 127 and git.code ~= 124
  if state ~= nil and state.vcs == "jj" and git_blind then
    -- A non-colocated jj checkout answers jj and nothing of git's, and the reads
    -- below are git's. The conversion is jj's own command -- git never mutates a
    -- jj checkout -- and it is idempotent, so a second detection runs it too and
    -- has nothing to report.
    local converted, convert_reason = run_in_shell("jj git colocation enable", root)
    if converted == nil or converted.code ~= 0 then
      return nil, "could not turn " .. root .. " into a colocated jj checkout: "
        .. first_line(converted and converted.stderr or convert_reason)
        .. ". Run jj git colocation enable there to see why."
    end
    notices[#notices + 1] = "Converted " .. root
      .. " into a colocated jj checkout with jj git colocation enable, so git can read it."
  end

  -- The listing is a read, so it carries the flag and runs in a jj checkout as
  -- well: the base is its first record, which is the primary checkout from
  -- whatever directory git is asked in.
  local listing, listing_reason = run_in_shell(
    "git --no-optional-locks worktree list --porcelain", root)
  if listing == nil or listing.code ~= 0 then
    if bare_root then
      return nil, why
    end
    return nil, "git could not list the worktrees of " .. root .. ": "
      .. first_line(listing and listing.stderr or listing_reason)
  end
  local worktrees = M.parse_worktrees(listing.stdout)
  if bare_root then
    local first = worktrees[1]
    if first == nil or not first.bare then
      return nil, why
    end
    -- The listing's own first record is the root here, because the probe that
    -- would have named one refused: at a bare root the two are the same directory.
    root = first.path
    -- A jj wrapper keeps its jj repo inside main, so the root's own probes answer
    -- nothing of jj's: the directory is a bare repository, and that is all git can
    -- say about it. One probe in the checkout beside it is what tells a jj wrapper
    -- from a git one. Without it this directory reads as a git project, and a new
    -- directory would be made with git worktree add in a repository jj owns.
    local inner = run_in_shell("jj workspace root", root .. "/main")
    if probe_root(inner) ~= nil then
      vcs = "jj"
    end
  end
  local base = M.base_dir(worktrees, root)

  -- Only the absolute form of the common directory names a project: the plain one
  -- prints ".git", which project_from_common_dir refuses rather than turn into
  -- empty strings.
  local common, common_reason = run_in_shell(
    "git --no-optional-locks rev-parse --path-format=absolute --git-common-dir", root)
  if common == nil or common.code ~= 0 then
    return nil, "git could not name the common directory of " .. root .. ": "
      .. first_line(common and common.stderr or common_reason)
  end
  local common_dir = (common.stdout or ""):gsub("%s+$", "")
  local named = M.project_from_common_dir(common_dir)
  if named == nil then
    return nil, "could not resolve the project name of " .. root
      .. " from the common directory git named (" .. common_dir
      .. "); run git rev-parse --path-format=absolute --git-common-dir there to see it"
  end

  return {
    vcs = vcs,
    root = root,
    base = base,
    main = M.main_dir(worktrees, base),
    name = named.name,
    notices = notices,
    -- The listing this call already read, record by record: the flow's one
    -- answer to "which names does this project already use for a checkout",
    -- which is what a new directory must not be. Reading it a second time
    -- would be the same read twice, and a second way for it to fail.
    checkouts = worktrees,
  }
end

-- bd's own way of saying a directory has no database. A failure that says
-- something else is a different problem -- a shim that cannot find its program, a
-- locked database -- and calling that "no database" would be a lie.
local NO_DATABASE = "no beads database"

-- Whether the project has a beads database, asked from the main worktree: in
-- the wrapper layout the root holds only .git and the database beside it, and bd
-- finds <wrapper>/.beads by walking UP from main. Nothing redirects it -- main
-- carries no .beads of its own, which is what the wrapper tests assert.
--
-- Returns true, or false and the reason bd gave: nil when bd ran and reported no
-- database itself, and a message when bd could not be started or failed.
function M.has_beads(main)
  local reply, reason = run_in_shell("bd ready --json", main)
  if reply == nil then
    return false, "bd could not be run in " .. main .. ": " .. tostring(reason)
  end
  if reply.code == 0 then
    return true
  end
  local said = first_line(reply.stderr)
  if said:lower():find(NO_DATABASE, 1, true) ~= nil then
    return false
  end
  -- bd ran and failed for a reason of its own; "could not be run" is for the
  -- reply == nil case above, where there was no bd to ask.
  return false, "bd failed in " .. main .. ": " .. said
end

-- The working directory of the terminal behind ctx's block, or nil when Rex
-- cannot say: the foreground process first, since that is where the user
-- really is, then the shell the terminal started.
local function block_cwd(ctx)
  local called, process = pcall(rex.block.call, "com.superlogical.terminal", "process", {
    session_id = ctx.session_id,
    block_id = ctx.block_id,
  })
  if not called or type(process) ~= "table" then
    return nil
  end
  local foreground = process.foreground
  if type(foreground) == "table" and type(foreground.cwd) == "string" and foreground.cwd ~= "" then
    return foreground.cwd
  end
  local child = process.child
  if type(child) == "table" and type(child.cwd) == "string" and child.cwd ~= "" then
    return child.cwd
  end
  return nil
end

-- The agent names the agent question offers, in the order it offers them: the
-- first is the one an unasked question takes. Unset means the one configured
-- agent, so a configuration that names no list still gets the question -- the
-- agent, or none -- rather than no question at all.
local function agent_choices()
  local agents = M.options.agents
  if type(agents) ~= "table" or #agents == 0 then
    return { M.options.agent }
  end
  return agents
end

-- The ready beads as records, from new-work.sh's tested filter: the jq that
-- drops molecule steps and gate containers, and sorts by priority then id, is
-- the one thing this flow did not rewrite.
local function ready_beads(main)
  local reply, reason = run_script({ "beads", "--main", main }, main)
  if reply == nil then
    return nil, "could not list the ready beads in " .. main .. ": " .. tostring(reason)
  end
  if reply.code ~= 0 then
    return nil, "could not list the ready beads in " .. main .. ": " .. first_line(reply.stderr)
  end
  return M.bead_rows(reply.stdout)
end

-- The base question's rows, in the order new-work.sh prints them: the opening
-- answer first, then the rest. The project's vcs decides where they come from
-- -- a git project's refs, or a jj project's bookmarks -- so it travels with
-- the lookup rather than being guessed there.
local function base_choices(main, vcs)
  local words = { "bases", "--main", main, "--vcs", vcs }
  -- A configured base names the answer the question opens on. There is no "let
  -- the tool choose" answer any more, so nothing here is a false.
  if type(M.options.base) == "string" then
    words[#words + 1] = "--base"
    words[#words + 1] = M.options.base
  end
  local reply, reason = run_script(words, main)
  if reply == nil then
    return nil, "could not read the bases of " .. main .. ": " .. tostring(reason)
  end
  if reply.code ~= 0 then
    return nil, "could not read the bases of " .. main .. ": " .. first_line(reply.stderr)
  end
  return M.base_rows(reply.stdout)
end

-- The branch name the bead derives, from new-work.sh's tested type-to-prefix
-- map: bug, chore and spike keep their prefix, feature and task read feat, and
-- only the last dash-separated segment of the id is kept. Nothing at all -- a
-- bead whose id leaves no name -- opens the question empty rather than stopping
-- it.
local function branch_default(main, bead, issue_type)
  if type(bead) ~= "string" or bead == "" then
    return M.random_branch_name()
  end
  local reply = run_script({ "branch-default", "--type",
    issue_type ~= "" and issue_type or "other", "--id", bead }, main)
  if reply == nil or reply.code ~= 0 then
    return ""
  end
  return (tostring(reply.stdout or ""):gsub("%s+$", ""))
end

-- The checkouts this project already has beside its main checkout, as records of
-- the name each one answers to and the directory it really lives in: a branch
-- record names the branch and the directory, which a worktree name of its own can
-- make different from the branch's own, and a directory-only record names the
-- directory twice, because nothing there names a branch -- a jj workspace is
-- listed as detached, and it is registered under its directory name.
--
-- Only the records beside the main checkout are taken, because the new directory
-- is that directory's sibling: a checkout sharing a name elsewhere in the tree is
-- no collision at all. A jj workspace created somewhere else is likewise not
-- listed here, and its name -- which jj keeps unique -- is the create's to refuse
-- at create time, in the pane, with jj's own words.
local function taken_checkouts(checkouts, main)
  local parent = tostring(main or ""):match("^(.*)/[^/]+$")
  local taken = {}
  for _, checkout in ipairs(checkouts or {}) do
    local path = tostring(checkout.path or "")
    local dir_parent, dir = path:match("^(.*)/([^/]+)$")
    -- The record for the main checkout itself is taken too -- it is a checkout
    -- beside its own parent like any other -- so a refusal about it must not say
    -- it lives "beside" itself; `primary` is how the message tells them apart.
    if parent ~= nil and dir ~= nil and dir_parent == parent then
      local branch = type(checkout.branch) == "string" and checkout.branch or ""
      -- The record whose directory IS the main checkout: its refusal says so,
      -- rather than pointing at a sibling of the checkout it is.
      local primary = path == tostring(main or "")
      if branch ~= "" then
        taken[#taken + 1] =
          { name = branch, dir = dir, is_branch = true, primary = primary }
      else
        taken[#taken + 1] = { name = dir, dir = dir, primary = primary }
      end
    end
  end
  return taken
end

-- Whether git would accept this as a branch name, asked of git itself -- in a jj
-- checkout too, because git's own rule is the validator both VCSs share. It is a
-- read, so it carries --no-optional-locks like every other one: a colocated jj
-- checkout's git must never take a lock just to answer a question.
--
-- The reply is compared with the name that went in because check-ref-format
-- *expands* a name like @{-1} and prints what it resolved to: only an answer
-- equal to the input says the input is a branch name.
local function branch_problem(name, cwd)
  if name == "" then
    return "the branch name is empty"
  end
  local reply, reason = run(
    { "git", "--no-optional-locks", "check-ref-format", "--branch", name }, cwd)
  if reply == nil then
    return "could not check the branch name " .. name .. ": " .. tostring(reason)
  end
  if reply.code ~= 0 then
    return "not a branch name: " .. name .. " (" .. first_line(reply.stderr) .. ")"
  end
  if (tostring(reply.stdout or ""):gsub("%s+$", "")) ~= name then
    return "not a branch name: " .. name
  end
  return nil
end

-- Whether this project already has the branch -- or, in a jj project, the
-- bookmark -- under this name, which is what decides between a create and an
-- attach: a git create of a name that exists fails with git's own words, and a
-- jj create of a bookmark that exists fails in the one step after the workspace
-- is already there. Both probes run in the login shell like every other driver
-- here, because jj is on the shell's PATH and not on Rex's.
--
-- git's answer is `rev-parse --verify --quiet refs/heads/<branch>`: the only
-- read of the two that has no side effect and no lock, so it carries
-- --no-optional-locks like every other read in this module. jj's is
-- `bookmark list <branch>`, which takes the name as a pattern kind of its own --
-- a plain word matches exactly, never as a prefix -- and prints one line per
-- bookmark it matched. Either reply is read by M.name_taken, whose three
-- answers are pinned in test/pure_test.lua.
local function branch_taken(vcs, branch, cwd)
  if vcs == "jj" then
    return M.name_taken(run_in_shell(
      "jj bookmark list " .. quote(branch) .. " -T " .. quote('name ++ "\\n"'), cwd))
  end
  return M.name_taken(run_in_shell(
    "git --no-optional-locks rev-parse --verify --quiet "
      .. quote("refs/heads/" .. branch), cwd))
end

-- The state directory and file this host's environment names, which is where the
-- last launch's agent is remembered: $XDG_STATE_HOME/rex-config/state, or
-- ~/.local/state/rex-config/state. Which one is M.state_dir_for's question, asked
-- here so it can be tested without an environment to set.
local function state_dir()
  local xdg = os and os.getenv and os.getenv("XDG_STATE_HOME")
  local home = os and os.getenv and os.getenv("HOME")
  return M.state_dir_for(xdg, home)
end

-- The one file in it, from the same two variables: the rule for where it lives
-- is M.state_file_for's, asked here so that the read and the read-back of a
-- memory cannot disagree about the path.
local function state_file()
  local xdg = os and os.getenv and os.getenv("XDG_STATE_HOME")
  local home = os and os.getenv and os.getenv("HOME")
  return M.state_file_for(xdg, home)
end

-- io is not there in every host Rex embeds (a sandboxed script has none of it),
-- so a file that cannot be opened is nil and never an error: the memory then
-- lives in this module alone, for the life of the process.
local function open_file(path, mode)
  if io == nil or io.open == nil then
    return nil
  end
  local ok, file = pcall(io.open, path, mode)
  if not ok then
    return nil
  end
  return file
end

-- The in-memory half of the memory: what this process wrote, read back by it.
-- nil means nothing has been remembered here, and an empty string is the
-- remembered "(none)" -- which is an answer, not a missing one.
local remembered_here = nil

-- The agent the last launch chose, or nil when nothing is remembered. A name the
-- list no longer offers is nothing remembered: the question would open filtered
-- to a row that is not there.
function M.remembered_agent(names)
  local name = remembered_here
  if name == nil then
    local file = open_file(state_file(), "r")
    if file ~= nil then
      local text = file:read("*a") or ""
      file:close()
      name = M.agent_from_state(text)
    end
  end
  if name == nil or name == "" then
    return name
  end
  for _, offered in ipairs(names or {}) do
    if offered == name then
      return name
    end
  end
  return nil
end

-- And the answer back into it, written before the tab is made so a launch that
-- fails still counts as the agent that was chosen. A directory that cannot be
-- made and a file that cannot be written are both discarded: a launch is worth
-- more than the memory of it.
function M.remember_agent(name)
  if type(name) ~= "string" then
    return false
  end
  remembered_here = name
  local dir = state_dir()
  -- mkdir in the host's own argv, no shell in the way, and only where rex is
  -- there to run it: a host that has neither is one whose memory this process
  -- keeps alone.
  if type(rex) == "table" and rex.exec ~= nil then
    pcall(rex.exec, { "mkdir", "-p", dir })
  end
  local file = open_file(state_file(), "w")
  if file == nil then
    return false
  end
  file:write("agent=" .. name .. "\n")
  file:close()
  return true
end

-- Attach to the target session, because a session method only reaches a session
-- the connection is attached to: the app is attached to the session it shows,
-- which is not necessarily the project's, so without this session.new_window
-- below -- the call that makes the tab -- fails with "stream is not attached to
-- session". An attach adds to the attachments a connection already has, so it
-- takes nothing away from the session the user is looking at, and it stays for as
-- long as the connection does: nothing here detaches.
--
-- The reply carries the session's view, so this is where the tabs that already
-- exist are read too, which is what keeps a second press from making a second
-- tab. Returns the windows, or nil and the reason it could not attach.
local function attach_session(session_id)
  local attached, reason = call("session.attach", { session_id = session_id })
  if attached == nil then
    return nil, reason
  end
  -- No view means no list of tabs, and "no list of tabs" is not "no tabs": read
  -- as one it would make another tab, and take another claim, for a branch that
  -- already has one. So this is refused rather than guessed at.
  if type(attached) ~= "table" or type(attached.view) ~= "table" then
    return nil, "session.attach returned no view, so there is no list of tabs"
  end
  -- A view without windows is a session with none: the server leaves an empty
  -- list out (measured: a session created with no windows answers attach with
  -- label, revision and session_id only), so this is where the first tab comes
  -- from. A windows field that is there and is not a list is a third thing -- a
  -- shape this cannot read -- so it is refused by name rather than counted as
  -- an empty session: otherwise every press would make another tab and another
  -- claim.
  local windows = attached.view.windows
  if windows == nil then
    return {}
  end
  if type(windows) ~= "table" then
    return nil, "session.attach returned a view whose windows are a " .. type(windows)
      .. ", so there is no list of tabs"
  end
  return windows
end

-- The project's session when it is already there, listed rather than made: nil
-- means this project has none yet, and a second value says so when the list
-- itself could not be read -- which is a refusal, not an empty answer.
local function existing_session(project)
  local listed, list_reason = call("session.list")
  if listed == nil then
    return nil, "could not list Rex's sessions: " .. list_reason
  end
  return M.session_for(listed.sessions, project), nil
end

-- The project's session, made with one tab called main in the main worktree:
-- that is the convention the rest of the flow assumes, so a project opened here
-- for the first time starts out right.
local function create_session(project, main)
  local created, create_reason = call("session.create", {
    label = project,
    initial_windows = {
      {
        window_label = "main",
        layout = rex.layout.block{
          flavor = "com.superlogical.terminal.shell",
          label = "main",
          options = { cwd = main },
        },
      },
    },
  })
  if created == nil then
    return nil, "could not create the " .. project .. " session: " .. create_reason
  end
  return created.session_id
end

-- The one thing from an answer that travels inside a command line is the bead
-- id, so it is checked against the shape bd's ids have before it goes in.
local BEAD_ID = "^[%w][%w%._%-]*$"

-- Claim the bead, from the main worktree, which is where the database is
-- reachable. nil means it is claimed; a message says why it is not.
local function claim_bead(bead, main)
  if bead:match(BEAD_ID) == nil then
    return "not a bead id: " .. bead
  end
  local reply, reason = run_in_shell("bd update " .. bead .. " --claim", main)
  if reply == nil then
    return "could not claim " .. bead .. ": " .. tostring(reason)
  end
  if reply.code ~= 0 then
    return "could not claim " .. bead .. ": " .. first_line(reply.stderr)
  end
  return nil
end

-- Show the session, and the tab in it. Rex runs an action from a key or the
-- palette itself, so a queued client action is accepted there; a hand-run
-- `rex do` has no invocation to queue against, so the app's clients are asked
-- directly instead, which needs Remote Control on. nil means shown.
local function show_session(ctx, session_id, window_id)
  local origin = ctx.origin
  local args = { session_id = session_id }
  if window_id ~= nil then
    args.window_id = window_id
  end
  if origin == "key" or origin == "palette" then
    -- The closure, not the call's arguments: rex.client may be missing entirely,
    -- and that lookup is what has to be caught.
    local queued, reason = pcall(function()
      return rex.client.queue("session.select", args)
    end)
    if not queued then
      return tostring(reason)
    end
    return nil
  end

  local listed, list_reason = call("client.list", { kinds = { "app" } })
  if listed == nil then
    return list_reason
  end
  local clients = type(listed.clients) == "table" and listed.clients or {}
  if #clients == 0 then
    return "no app client is connected"
  end
  local said = {}
  for _, client in ipairs(clients) do
    local request = { client_id = client.client_id, action = "session.select", args = args }
    if type(origin) == "string" and origin ~= "" then
      request.origin = origin
    end
    local performed, reason = call("client.perform", request)
    if performed ~= nil then
      return nil
    end
    said[#said + 1] = tostring(reason)
  end
  return table.concat(said, "; ")
end

-- The second half of the flow, where the questions have been answered: the
-- project's session, the tab named after the branch, the claim, and the create
-- inside the tab. It runs in the project's root and its main checkout rather
-- than anywhere the key was pressed, so the tab and every bd call are in the one
-- directory the database is reachable from.
-- The order is the safety, and it is three refusals before anything is made.
-- The project's session is listed but not created, and if it is already there
-- it is attached so a branch that already has a tab returns that tab and
-- nothing else happens -- the repeat press, found first because its own
-- checkout is one of the names the guard below reads. Then the checkout's name
-- and directory are decided, which is where a name the project already has is
-- refused, and then whether the name is already a branch, which is the one
-- question that turns the tab's create into an attach. Only after all three is
-- the session made (when the project had none), the bead claimed, and the tab
-- made: a refused name leaves nothing behind.
local function start_work(ctx, project, answers)
  local main, branch = project.main, answers.branch

  local session, session_reason = existing_session(project.name)
  if session_reason ~= nil then
    error(session_reason, 0)
  end

  -- Attach, or the refusal that names what could not be reached. A session that
  -- was already there is attached so its tabs can be read; a session this call
  -- had to make is attached so the window further down can be made in it.
  local function attached(session_id)
    local windows, attach_reason = attach_session(session_id)
    if windows == nil then
      error("could not attach to the " .. project.name .. " session: " .. attach_reason, 0)
    end
    return windows
  end

  -- A second press for the same branch finds its tab here: one tab, one worktree
  -- and one claim, whatever the questions were answered with. This runs before
  -- the name is judged below, because a name that is taken by this branch's own
  -- checkout is exactly what a repeat press looks like.
  if session ~= nil then
    local existing = M.find_tab(attached(session), branch)
    if existing ~= nil then
      local show_reason = show_session(ctx, session, existing)
      if show_reason ~= nil then
        error("could not show " .. branch .. ": " .. show_reason, 0)
      end
      return { window_id = existing, created = false }
    end
  end

  -- The checkout's name and directory, decided here rather than with the
  -- questions: the tab this branch would have was just found not to exist, so a
  -- name that is taken belongs to some other checkout. A second press on the same
  -- answers returned above, which is why its own checkout cannot refuse it. A
  -- blank worktree answer is the branch's own directory name.
  local wanted = answers.worktree
  if type(wanted) ~= "string" or wanted == "" then
    wanted = branch
  end
  local name, name_reason = M.worktree_name(
    wanted, taken_checkouts(project.checkouts, main))
  if name == nil then
    error(name_reason, 0)
  end
  local path = M.workspace_dir(main, name)
  if path == nil then
    error("could not decide where " .. name .. " would go: the main checkout is " .. main
      .. ", which this flow cannot put a directory beside; start the flow from a"
      .. " checkout whose main worktree is a directory of its own", 0)
  end

  -- Whether this name is already a branch -- or a bookmark -- here, which is the
  -- one thing that turns the tab's create into an attach. It is asked after the
  -- guard above and not before it: a name whose directory is taken is a
  -- directory problem, refused in this flow's own words, while a name that
  -- exists only as a branch is a checkout waiting to be attached. Read from the
  -- main checkout, so the branch is the one this project's repository has.
  local taken = branch_taken(project.vcs, branch, main)

  -- What the wrapper is told the ref and mode are. An attach starts from the
  -- branch itself in a jj project, because there the ref is what the new
  -- workspace's working copy sits on and the bookmark step a create does is
  -- exactly the step an attach skips; git's attach names the branch on its own
  -- (`git worktree add <path> <branch>`), so git ignores the ref word -- and it
  -- gets no remote either, because a fetch there would freshen a ref the tab
  -- never uses and could print "starts from origin/main as it is" over a tab
  -- that starts from itself.
  local ref, ref_remote = answers.base, answers.base_remote
  if taken then
    ref_remote = nil
    if project.vcs == "jj" then
      ref = branch
    end
  end

  -- The project's session, made now if it had none. This is after the guard and
  -- after the probe on purpose: a refused name leaves no session behind, where a
  -- session made first would leave one holding a main tab for work that never
  -- started. Attaching it is not optional -- a window is made in the session the
  -- connection is attached to -- and a session made here has no tab to find, so
  -- its view is not read.
  if session == nil then
    local made, made_reason = create_session(project.name, main)
    if made == nil then
      error(made_reason, 0)
    end
    session = made
    attached(session)
  end

  -- The bead is claimed before the tab exists, so an agent never starts on a
  -- bead that is not its own. The claim comes after the attach above rather
  -- than before it: an attach that fails is the app not talking at all, and a
  -- bead already claimed for a tab nobody could make is a bead left in progress
  -- with nothing working on it. A claim that fails, in turn, leaves nothing
  -- behind but a session this project is meant to have anyway.
  local bead = answers.bead
  if type(bead) == "string" and bead ~= "" then
    local claim_reason = claim_bead(bead, main)
    if claim_reason ~= nil then
      error(claim_reason, 0)
    end
  end

  local created, create_reason = call("session.new_window", {
    session_id = session,
    window_label = branch,
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell",
      label = branch,
      options = {
        cwd = main,
        -- Which vcs mutates the new checkout, the name it is registered under,
        -- and the directory it is made at: all decided before this tab existed,
        -- so the wrapper is given them rather than reading them back.
        command = M.new_tab_argv(project.name, {
          bead = answers.bead,
          title = answers.title,
          branch = branch,
          vcs = project.vcs,
          name = name,
          path = path,
          create = not taken,
          base = ref,
          base_remote = ref_remote,
          agent = answers.agent,
          prompt = answers.prompt,
          blank = answers.blank,
        }),
        -- Nothing keeps the pane open: the command it runs ends in a login
        -- shell, so the pane lives as long as that shell does and the tab closes
        -- when the user leaves it. A kept-open pane with no program in it is
        -- exactly the dead tab this wrapper replaces.
      },
    },
  })
  if created == nil then
    -- The claim was taken before the tab, so this is the one failure that can
    -- leave a bead in progress with nothing working on it. Saying how to give
    -- it back is the remedy; without it the bead would have to be found and
    -- released by hand. `bd unclaim` is bd's own word for exactly that, with no
    -- quoting to mistype.
    local release = ""
    if type(answers.bead) == "string" and answers.bead ~= "" then
      release = "; the bead is still claimed, so release it with: bd unclaim " .. answers.bead
    end
    error("could not make the " .. branch .. " tab in the " .. project.name .. " session: "
      .. create_reason .. release, 0)
  end

  -- The tab exists from here on: failing to show it is reported, and the tab
  -- is left where the user can still reach it.
  local show_reason = show_session(ctx, session, created.window_id)
  if show_reason ~= nil then
    error("the " .. branch .. " tab was created, but Rex could not show it: " .. show_reason, 0)
  end
  return { window_id = created.window_id, created = true }
end

-- The answer to one question, or the end of the flow.
--
-- rex.ui answers nil and a reason when nobody answered. "cancelled" is the
-- person saying no: the action returns nothing and says nothing, because the
-- prompt closing is already the answer. Every other reason -- timeout, busy,
-- no_client, unsupported, failed -- is a refusal, and it names the question,
-- since a bare "timeout" would not say what went unanswered.
local function answered(step, value, reason)
  if value ~= nil then
    return value
  end
  if reason == "cancelled" then
    return nil
  end
  error(step .. " could not be answered: " .. tostring(reason or "failed"), 0)
end

-- Whether this Rex build can be asked anything. The lookup is inside a pcall
-- because rex.ui may not exist on an older server at all; the prompts
-- themselves are never inside one, since a prompt in a frame that cannot pause
-- is reported as unsupported and would answer nothing.
local function can_ask()
  local has_ui, ui = pcall(function() return rex.ui end)
  return has_ui and type(ui) == "table"
    and type(ui.input) == "function" and type(ui.pick) == "function"
end

-- Ask the six questions the flow has, skipping the ones a caller already
-- answered, then start the work.
--
-- The order is bead, branch, worktree, base, agent, prompt, and every one of
-- them is a rex.ui call inside this action's run -- a frame that can wait. The
-- whole float-and-hand-back architecture existed because a key-bound action
-- could not; that constraint is gone.
--
--   rex do work_new                          -- asks all six
--   rex do work_new bead=pmm-iris-608        -- asks the other five
--   rex do work_new bead= branch=feat/x worktree= base=@ agent=pi prompt=
--
-- An empty string is an answer where it means something: bead = "" is no bead,
-- agent = "" starts none, worktree = "" is the branch's own directory name, and
-- prompt = "" says nothing to the agent.
--
-- The answers that leave here are the six questions' own, plus the worktree name.
-- What that name becomes -- its directory, and whether the project already has
-- it -- is start_work's, because only there is the tab known not to exist.
function M.work_new(ctx, args)
  ctx = ctx or {}
  args = args or {}

  local cwd = block_cwd(ctx)
  if cwd == nil then
    error("cannot tell which directory this terminal is in", 0)
  end
  local project, reason = M.project_for(cwd)
  if project == nil then
    error(reason, 0)
  end
  -- A detection that had to change something says so, in this run's own voice
  -- and once: the notice belongs to the call that made the change, and a person
  -- who never saw it would have a converted checkout and no idea why.
  for _, notice in ipairs(project.notices or {}) do
    rex.log("info", notice)
  end
  local beads, beads_reason = M.has_beads(project.main)
  if not beads then
    if beads_reason ~= nil then
      error(beads_reason, 0)
    end
    error("beads is required, but no beads database was found in " .. project.main, 0)
  end
  if not can_ask() then
    error("this Rex build cannot ask anything (no rex.ui), so work_new has no questions to ask", 0)
  end

  -- a. The bead: the ready ones, or none.
  local bead, title, issue_type = args.bead, args.title, ""
  if bead == nil then
    local rows, rows_reason = ready_beads(project.main)
    if rows == nil then
      error(rows_reason, 0)
    end
    local choice = answered("the bead question", rex.ui.pick{
      title = M.bead_question_title(project.name, rows),
      placeholder = "Type to filter",
      items = M.bead_items(rows),
      confirm = "Start",
    })
    if choice == nil then
      return nil
    end
    if choice == M.NO_BEAD then
      bead, title = "", ""
    else
      bead = choice
      for _, row in ipairs(rows) do
        if row.id == choice then
          title, issue_type = row.title, row.issue_type
          break
        end
      end
    end
  end

  -- The bases are read before the branch is asked for, so that question can say
  -- what the new branch will start from; which of them is the answer is settled
  -- at (d).
  local bases, bases_reason = base_choices(project.main, project.vcs)
  if bases == nil then
    error(bases_reason, 0)
  end

  -- b. The branch: derived from the bead, or a name of its own when there is
  -- no bead. git is the judge of it, and the refusal says why.
  local branch = args.branch
  if branch == nil then
    local opening = bases[1] and bases[1].ref or ""
    local text = answered("the branch question", rex.ui.input{
      title = "Branch for the new worktree",
      placeholder = opening ~= "" and ("starts from " .. opening) or "starts from no base",
      value = branch_default(project.main, bead, issue_type),
      confirm = "Create branch",
    })
    if text == nil then
      return nil
    end
    branch = (tostring(text):gsub("^%s+", ""):gsub("%s+$", ""))
  end
  local branch_reason = branch_problem(branch, project.main)
  if branch_reason ~= nil then
    error(branch_reason, 0)
  end

  -- c. The worktree: the name the checkout is made under. The question opens on
  -- the branch's own directory name, and a blank answer means that name; a name
  -- of its own is allowed and is still a name rather than a path. Which directory
  -- that name becomes, and whether it is one this project already has, is decided
  -- in start_work, once the tab is known not to exist yet.
  local worktree = args.worktree
  if worktree == nil then
    local text = answered("the worktree question", rex.ui.input{
      title = "Worktree name",
      placeholder = "blank means " .. M.sanitize_branch(branch),
      value = M.sanitize_branch(branch),
      confirm = "Use this worktree name",
    })
    if text == nil then
      return nil
    end
    worktree = (tostring(text):gsub("^%s+", ""):gsub("%s+$", ""))
  end
  if worktree ~= "" then
    local problem = M.worktree_problem(worktree)
    if problem ~= nil then
      error(problem, 0)
    end
  end
  -- d. The base: one of the rows, the first of which is the one a bare Return
  -- takes. Every row names a ref, so the tab is given that ref; there is no
  -- "let the tool choose" answer left to travel as anything else.
  local base, base_remote = args.base, args.base_remote
  if base == nil then
    local choice = answered("the base question", rex.ui.pick{
      title = "Base for the new branch",
      placeholder = "Type to filter",
      items = M.base_items(bases),
      confirm = "Start",
    })
    if choice == nil then
      return nil
    end
    local row = bases[1] or { ref = "", remote = "" }
    for _, candidate in ipairs(bases) do
      if candidate.ref == choice then
        row = candidate
        break
      end
    end
    base = row.ref
    base_remote = row.remote ~= "" and row.remote or nil
  end

  -- e. The agent: the configured names, or none. The agent the last launch
  -- chose arrives as the filter, which narrows the list to that one row, so a
  -- bare Return takes it -- a single-choice pick has no other way to preselect.
  local agent = args.agent
  if agent == nil then
    local names = agent_choices()
    local remembered = M.remembered_agent(names)
    local choice = answered("the agent question", rex.ui.pick{
      title = "Agent for the new tab",
      placeholder = "Type to filter",
      value = remembered == "" and NO_AGENT_TITLE or (remembered or ""),
      items = M.agent_items(names),
      confirm = "Start",
    })
    if choice == nil then
      return nil
    end
    agent = choice == M.NO_AGENT and "" or choice
    -- Written before the tab, so a launch that fails still counts as the agent
    -- that was chosen.
    M.remember_agent(agent)
  end

  -- f. The prompt: the configured template for the bead -- or for no bead --
  -- as the field's text, which the person can edit or clear. A cleared field is
  -- an answer: the agent starts and is told nothing, and blank says so, because
  -- new_tab_argv would otherwise fill the place with the template's own text.
  local prompt = args.prompt
  local blank = args.blank
  if prompt == nil then
    local value
    if type(bead) == "string" and bead ~= "" then
      value = M.render_prompt(M.options.bead_prompt, {
        id = bead,
        title = title,
        branch = branch,
        project = project.name,
      })
    else
      value = M.options.no_bead_prompt
    end
    local text = answered("the prompt question", rex.ui.input{
      title = "Prompt for the agent",
      placeholder = "cleared means the agent is told nothing",
      value = value,
      confirm = "Start",
    })
    if text == nil then
      return nil
    end
    prompt = text
  end
  if prompt == "" then
    blank = true
  end

  return start_work(ctx, project, {
    bead = bead,
    title = title,
    branch = branch,
    -- The name the checkout is made under, or "" for the branch's own: start_work
    -- turns it into a directory once it knows the tab is not already there.
    worktree = worktree,
    base = base,
    base_remote = base_remote,
    agent = agent,
    prompt = prompt,
    blank = blank,
  })
end

-- Options from the configuration file, then the action. run takes the action's
-- context and its optional answers.
local actions_registered = false

function M.setup(opts)
  -- Two passes: what cannot be used is refused before anything is applied, so a
  -- table with one bad value leaves the options as they were rather than half
  -- set, which assigning as pairs() walks the table would do.
  for key, value in pairs(opts or {}) do
    -- agent_args is spread into the tab's argv, so a string here is one step
    -- from an ipairs over a non-table: refused by name.
    if key == "agent_args" and type(value) ~= "table" then
      error(string.format(
        'rex-config: agent_args must be a list of arguments, not a %s', type(value)), 0)
    end
    -- agents reaches the agent question as its rows, so a string here is the
    -- same mistake in a different shape, and a name that is not a string would
    -- reach the question as nothing at all.
    if key == "agents" then
      if type(value) ~= "table" then
        error(string.format(
          'rex-config: agents must be a list of agent names, not a %s', type(value)), 0)
      end
      for _, name in ipairs(value) do
        if type(name) ~= "string" or name == "" then
          error('rex-config: agents must be a list of agent names, so each one is a non-empty string', 0)
        end
      end
    end
  end

  for key, value in pairs(opts or {}) do
    if KNOWN_OPTION[key] then
      M.options[key] = value
    else
      rex.log("warn", string.format('rex-config: unknown option "%s" ignored; options are %s',
        tostring(key), table.concat(OPTION_NAMES, ", ")))
    end
  end

  -- Registering twice would only warn about replacing an action, so a second
  -- setup{} keeps its options and leaves the actions alone.
  if actions_registered then
    return M
  end

  rex.action{
    name = "work_new",
    title = "New work: from a bead…",
    category = "New work",
    -- The answers as optional arguments: the flow asks only for the ones it was
    -- not given, which is what keeps a hand-run `rex do work_new bead=<id>`
    -- working without a person at the prompts.
    args = {
      type = "object",
      properties = {
        -- An id, or the empty string for "no bead".
        bead = { type = "string" },
        title = { type = "string" },
        branch = { type = "string" },
        -- A directory name, or the empty string for the branch's own.
        worktree = { type = "string" },
        -- The base a new branch starts from: a string is the ref to create
        -- from, the empty string names none (the base checkout's HEAD is what
        -- starts the work), and absent is a question to ask. The remote is
        -- present only for a ref that lives on one.
        base = { type = "string" },
        base_remote = { type = "string" },
        -- An empty string is the "(none)" row: a worktree and a shell.
        agent = { type = "string" },
        -- An empty string is "an agent, and nothing said to it".
        prompt = { type = "string" },
        blank = { type = "boolean" },
      },
    },
    run = function(ctx, args)
      return M.work_new(ctx, args)
    end,
  }
  -- Set only once the action is in, so a registration Rex rejects leaves the flag
  -- alone and a retry registers again.
  actions_registered = true

  return M
end

return M
