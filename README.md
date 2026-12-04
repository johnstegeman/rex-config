# rex-config

A Rex plugin for starting new work from a bead with one keystroke.

`ctrl+space>n` asks six questions in the command palette — the bead, the branch,
the worktree, the base, the agent and the prompt — and then opens a tab for that
branch in the project's own session, claims the bead, creates the branch and a
checkout for it with the project's own VCS, and starts your agent inside it
already working on the bead.

```
ctrl+space>n  →  bead · branch · worktree · base · agent · prompt
              →  a tab, a checkout, a claimed bead, and an agent on it
```

## What it does

1. `ctrl+space>n` runs the action `work_new`. It reads the focused terminal's
   directory, works out which project that is, and refuses (naming the reason)
   if the directory is no checkout it can work in — not a git worktree, not a
   jj workspace, and not a wrapper's bare root either — or the project has no
   beads database.
2. Otherwise it asks, in order:

   | # | Question | How | Opens on |
   |---|---|---|---|
   | a | **Bead** | `rex.ui.pick` over the ready beads, plus a last row *No bead: a branch and an agent only* | the whole list |
   | b | **Branch** | `rex.ui.input` | the bead's name — `bug/a4l` for `pmm-iris-a4l` — or `feat/<adjective>-<noun>` with no bead |
   | c | **Worktree** | `rex.ui.input`, a name and never a path | the branch's directory name, `bug-a4l` |
   | d | **Base** | `rex.ui.pick` over the base chain, the project's own answer first | that first row |
   | e | **Agent** | `rex.ui.pick` over `agents`, plus a *(none)* row | filtered to the agent the last launch used |
   | f | **Prompt** | `rex.ui.input` | `bead_prompt` for a bead, `no_bead_prompt` (empty) for none |

   Each one is answered with `enter`, and leaving a field as it opened is the
   usual answer. Cancelling any of them starts nothing and says nothing; a
   question that could not be put to you at all — the app went away, the prompt
   timed out, another one is already up — is refused with the reason named.

   A bead's row carries its title, its id and type underneath, its priority as
   `P<n>`, and an icon for the kind of work: a package for an epic, a star for a
   feature, a branch for a bug, a gear for a chore, code for a spike, a tag for
   a decision, a document for anything else. With nothing ready the pick holds
   that one *No bead* row and the title says `no ready beads in <project>`.

   A branch name is checked with `git check-ref-format --branch` before anything
   is made, and a name git refuses stops the flow with git's own reason: there
   is no way to re-ask inside a `rex.ui` prompt, and starting over is cheap.

   The worktree is the directory the checkout is made in, and it is a name and
   never a path: blank means the branch's own directory name, so `bug/58h` opens
   on `bug-58h`. A name holding a `/`, or one that is `.` or `..`, is refused,
   because that is a path rather than a name. A name that becomes a directory
   the project already has beside its `main` checkout is refused too, naming the
   checkout that is there — `feat/x` and `feat-x` are one directory and two
   names.

   The agent row *(none)* starts no agent at all: the tab is still made, the
   checkout still created and the bead still claimed, and the pane is a login
   shell in that checkout. The prompt you answered is printed above it, so
   nothing you wrote disappears.

   A cleared prompt field is an answer, not an empty question: the agent starts
   and is told nothing, and no word is appended to its command line.
3. Then, in the project's own session:
   - it finds the session by label, creating it with a `main` tab in the main
     checkout when it is not there yet;
   - selects the tab if one is already labelled with that branch — no new tab,
     no second claim, no second checkout;
   - otherwise claims the bead (`bd update <id> --claim`, run in the main
     checkout) and creates the tab, labelled with the branch, in the main
     checkout, running a small shell wrapper:

     ```
     export GIT_TERMINAL_PROMPT=0                        # before anything else
     git fetch --quiet <remote>                          # when the base lives on a remote;
                                                         # jj git fetch --remote <remote> in a jj project
     git worktree add -b <branch> <path> <base>           # the directory was decided before this line;
                                                         # jj workspace add --colocate --name <name> <path> -r <base>
     jj bookmark create <branch> -r @                     # jj projects only
     cd <path> && <agent> <prompt>
     exec "$SHELL" -l                                     # the shell the agent exits to
     ```

     Every value reaches that wrapper as a positional parameter, so no branch,
     base, directory, prompt or agent name is ever parsed as shell text, and the
     directory travels as an argument rather than being read back out of a
     tool's reply: it is computed before anything is created. A blank answer
     sends no prompt parameter at all, and a prompt whose first character is `-`
     travels with one leading space, so the agent reads a value rather than a
     flag. With no agent the `cd` goes straight to `exec "$SHELL" -l`, after
     printing the prompt above it.

   - and shows that session and tab in the app.

Rex answers a session's methods only on a connection attached to that session,
and the app is attached to the session it is showing, which is not necessarily
the project's. So the flow attaches to the project's session before it reads its
tabs or creates the new one, and stays attached — nothing detaches afterwards,
and attaching takes nothing away from the session you are looking at.

### Running one without the questions

Every answer is also an optional argument, so the action asks only for what it
was not given. From a terminal inside the project:

```bash
rex do work_new bead=pmm-iris-608            # asks the other five
rex do work_new bead= branch=feat/x worktree= base=@ agent=pi prompt=
```

`bead=` with nothing after it is the *No bead* row, `agent=` starts none,
`worktree=` is the branch's own directory name, and `prompt=` says nothing to
the agent that was started.

## The checkout: git or jj

Which VCS makes the checkout is the project's answer, not a question you are
asked. `jj workspace root` and `git rev-parse --show-toplevel` are both run in
the directory the key was pressed in, and between them they name three states:

- **plain git** — a git worktree and no jj workspace, so git makes the checkout;
- **colocated jj** — both answer, and jj wins the tie, because jj owns the
  changes in a colocated checkout;
- **non-colocated jj** — jj answers and git does not, and the checkout is
  converted in place with `jj git colocation enable`, one line in the log saying
  so, because the repository reads the flow needs are git's.

A wrapper's bare root is the one directory the flow accepts where neither probe
names anything, because nothing is checked out there: it reads `git worktree
list` at that root instead, takes `main` to be the checkout beside it, and asks
jj inside `main` whether the wrapper is a jj one.

In a jj checkout only jj mutates VCS state: the fetch is `jj git fetch`, the
checkout is `jj workspace add` and the branch is `jj bookmark create`. No git
process of the flow's writes to that repository.

**In a git project** the checkout is `git worktree add -b <branch> <dir> <base>`:
a new branch of its own, checked out in a new directory. **In a jj project** it
is `jj workspace add --colocate --name <name> <dir> -r <base>`: a second working
copy of the same repository, registered under the sanitized name you answered —
`feat/x` becomes the directory `feat-x`, and that is what `jj workspace list`
shows — with a fresh working copy commit on top of the base. The branch is named
after that, by `jj bookmark create <branch> -r @` inside the new workspace,
because a workspace's own name is not a branch — and a workspace that was made
while the bookmark was not says so, and names `jj bookmark set <branch> -r @` as
the command that finishes the job.

Both put the directory beside the `main` checkout you work in — `<wrapper>/<name>`
in the wrapper layout below — and neither runs any setup afterwards: no install,
no file copy, no hook file. A repository that needs preparing declares it in its
own `mise.toml`, and the policy the flow is built on is one sentence: **gates go
through `mise run`, and mise installs**. A repository adopts mise before its
hook file is deleted, so no gate ever depends on a file that is gone.

## The base

By default a new branch starts from a named ref, not from whatever this clone
last checked out. The rows are the project's own: a git project's come from
`git for-each-ref` over its branches and remote-tracking refs, a jj project's
from `jj bookmark list --all-remotes`.

In a git project the base question opens on the first of these that exists — the
same order orca uses:

1. the branch `refs/remotes/origin/HEAD` points at, as `origin/main`;
2. `origin/main`;
3. `origin/master`;
4. `main`;
5. `master`;

and on `@` — HEAD — when the clone has none of them. The rows after that
opening answer are `@`, then `main` and `master` where this clone has them,
deduplicated. The opening answer is never dropped, even when the ref does not
resolve: a base you name in configuration is the row that opens the question,
and the tab then starts from it exactly as it is.

In a jj project the question opens on the bookmark `main` when the repository
has one, then `master`, then the first bookmark jj listed, and on `@` when the
repository has no bookmark at all. The rows after it are the rest of the
bookmarks, in jj's own order. A bookmark that exists only on a remote is offered
as `<name>@<remote>`, which is the form jj resolves and the one its own hint
names: the bare name of a bookmark this checkout does not have is a revision jj
refuses.

Every row names a ref, and the row you pick is what the tab is given.

The tab is what fetches, and only when a branch is created from a ref that lives
on a remote: that ref's own remote is fetched first (`upstream`, not `origin`,
if that is where it lives), with a 30-second cap when `timeout` or `gtimeout` is
installed. In a jj project that fetch is `jj git fetch --remote <remote>`, so no
git process of the flow's opens the repository. `@` and a local branch carry no
remote and cost no fetch, and it is the ref record — not a slash in the name —
that says where a ref lives, so a local `feat/x` is never fetched. Nothing in
the questions touches the network: a fetch behind a prompt could hang on a
credential prompt nobody can see. `GIT_TERMINAL_PROMPT=0` makes the tab's fetch
fail instead of asking.

A failed fetch does not cost the work. One line on the pane says the branch
starts from the base as it is, and the create runs from that last-known position
anyway.

## Requirements

On the login shell's `PATH` (Rex actions run with a minimal `PATH`, so these are
looked up through your shell):

- **jj 0.47 or newer**, for a jj project and for the two jj recipes: the flow
  reads a jj project's bookmarks with `jj bookmark list --all-remotes` and
  makes a checkout with `jj workspace add --colocate`, and `jinit`/`jclone`
  build a wrapper's `main` with `jj git init --colocate` and name its workspace
  with `jj workspace rename`. A jj that is not installed is a loud error naming
  this floor, rather than a directory read as a plain git repository.
- **git 2.31 or newer**, for a git project and for the recipes below. One word
  sets that floor: the flow asks git for the project's common directory in its
  absolute form, `rev-parse --path-format=absolute --git-common-dir`, and
  `--path-format` arrived in 2.31. Every other git command here (`worktree list
  --porcelain`, `worktree add -b`, `rev-parse --verify`, `check-ref-format`)
  runs on older gits. The vendored `test/fixtures/CONTRACT.md` still says 2.28:
  that file is pi-rex's contract, not this flow's, and 2.31 is the extra
  requirement this flow's own read puts on top of it. Two recipes ask for more
  still: `ginit` and `jinit` seed their first commit with `git worktree add
  --orphan`, which arrived in **git 2.42** — so a machine on 2.31 runs the flow
  and the two `clone` recipes, and `ginit` and `jinit` are what say so.
- **bd**, for `bd ready` and for claiming the picked bead.
- **your agent** — default `pi`; anything that takes a prompt argument works.
- **jq**, only where the bead rows are parsed: `new-work.sh beads` reads
  `bd ready --json` with it. Nothing else in the flow needs `jq`.

`git` and `bash` are the exceptions to that: `git` is used from Rex's own
`PATH` as well as from your shell — the branch-name check is Rex's — and `bash`
is needed for `new-work.sh` (`pipefail`, process substitution).

Also needed:

- **beads in the project.** Beads is a hard requirement: a repository with no
  beads database is refused rather than run without one, because the whole flow
  is bead-driven.
- **Rex 0.1.0-preview.21 or later** (control API revision 18), for `rex.ui.input`
  and `rex.ui.pick`. An older server refuses the flow with a message instead of
  asking nothing.
- **Rex Remote Control** (Rex → Settings → Rex Server) for a `rex do work_new`
  run, which switches the app to the project's session from the command line.
  From a key or the palette the plugin queues the switch to the client instead
  and this is not needed.

## Install

Clone the repository into Rex's configuration directory, next to `init.lua`:

```bash
git clone <this repo> ~/.config/rex/rex-config
```

Then, in `~/.config/rex/init.lua`:

```lua
require("rex-config").setup{}
rex.bind("ctrl+space>n", "work_new")
```

Reload the configuration:

```bash
rex config check
rex config reload
```

The plugin finds `new-work.sh` beside its own `init.lua`, so there is nothing
else to point at. `ctrl+space>n` has to be bound to the action `work_new`, not
to a function: a prompt only pauses an action's own run.

## The wrapper layout and the four recipes

The flow works in any git or jj checkout, but the layout it was built for is a
*wrapper*: one directory that holds the repository and one checkout per branch
inside it, so a new checkout lands beside `main` rather than somewhere else in
the tree:

```
<dir>/.git    bare: the wrapper's one git store, with nothing checked out here
<dir>/main    the checkout work happens in, beside it
<dir>/<name>  every other checkout, beside `main`
<dir>/.beads  the beads database, beside the checkouts rather than inside one
```

Nothing is ever checked out at `<dir>` itself, and that is the point: a copy
there would be a second copy of every file above `main`, and a tool that searches
upward from inside a checkout would find it. A member package whose test script
is `vitest run -c ../../vitest.config.ts` found the root's copy and then could
not find vitest, because the root had no `node_modules`.

Four fish recipes build that layout, and they are versioned here, in
`fish/functions`, rather than living only in your fish configuration:

| Recipe | What it builds |
|---|---|
| `ginit <directory> <remote>` | the wrapper from an empty remote: a bare `<dir>/.git`, `<dir>/main` a worktree of it, and `<dir>/.beads` a fresh database pushed to that remote |
| `gclone <remote> <directory>` | the same wrapper from a repository that already exists; its database is recovered with `bd bootstrap` |
| `jinit <directory> <remote>` | the same wrapper with jj in charge of `main`: `<dir>/main` is a colocated jj workspace named `main`, holding the wrapper's one jj repo, and `<dir>/.beads` is a fresh database pushed to that remote |
| `jclone <remote> <directory>` | the same jj wrapper from a repository that already exists, with its database recovered |

All four build the one shape. What differs is how `main` is made — `git worktree
add main main` on its own for the git recipes, and then `jj git init --colocate`
in it and `jj workspace rename main` for the jj ones — and how the database
arrives: minted at the root and pushed by the two `init` recipes, recovered from
the remote by the two `clone` recipes.

`gclone` and `jclone` take the remote first and the directory second, and both
arguments are required: a missing one is a usage error rather than a directory
named after the remote. `ginit` and `jinit` assume the remote is a plain, empty
repository. `ginit` and `jinit` need git 2.42 or newer for their `git worktree
add --orphan` seed; the two `clone` recipes need nothing beyond the flow's own
floors.

Press the key from inside `<wrapper>/main` and the new checkout appears in the
wrapper beside it. From the wrapper root it works as well — the root is no
checkout at all, so the flow reads the checkouts it holds and asks jj inside
`main` which VCS owns the wrapper.

One consequence of a jj wrapper's jj repo living inside `main`: `git worktree
remove main`, or a `git clean -xdf` there, takes the jj repo with it, and every
sibling workspace's registration too.

### Setting up a project

All four recipes want the remote to exist first, and all four leave a wrapper
whose `main` checkout is where the flow starts.

A NEW project — the remote must be plain and empty (no README, no `.gitignore`):

```bash
gh repo create myproj --private                   # or create an empty repo in the UI
cd ~/Projects
ginit myproj git@github.com:you/myproj.git       # the git wrapper
jinit myproj git@github.com:you/myproj.git       # or the jj twin
```

An EXISTING project:

```bash
cd ~/Projects
gclone git@github.com:someone/thing.git thing    # the git wrapper
jclone git@github.com:someone/thing.git thing    # or the jj twin
```

Either way, `cd myproj/main` and the first `ctrl+space>n` creates
`myproj/<branch>` beside it. `ginit` and `jinit` mint a beads database and
push it to the remote; `gclone` and `jclone` recover the one already there with
`bd bootstrap`. Note the argument order: the two `init` recipes take the
directory first, the two `clone` recipes take the remote first. From the shell,
`gclone`, `jclone` and `jinit` leave you in `<wrapper>/main`; `ginit` stops at
the wrapper root — the directory that holds only the store, `main` and the
database — so `cd main` from there.

### Converting a git wrapper to a jj wrapper

A git wrapper and a jj wrapper are the same shape — a bare `.git` at the wrapper
root, `main` the one checkout beside it, `.beads` beside that — so converting one
to the other is a command in place, run in the git wrapper's `main`:

```bash
cd ~/Projects/thing/main
jj git init --colocate
jj workspace rename main
```

jj adopts the worktree as a colocated repo, which is what keeps `git status`
working there, and renames its one workspace from jj's `default` to `main` so
`jj workspace list` reads like `git worktree list`. It prints `Initialized a new
colocated jj repo inside a Git worktree` while it does that: the words are jj's,
the result is this layout, and nothing has gone wrong. It also hints that
`main@origin` is not tracked yet — `jj bookmark track main@origin` is the
follow-up, and it is what `jclone` does, so the local `main` follows the
remote's.

Nothing has to be pushed first, because nothing is rebuilt: the repository, its
branches and `.beads` all stay where they are. One thing is still worth doing
first. jj snapshots `main`'s working copy as it adopts it, so anything untracked
in there that should not be committed — a `.env` — belongs in the repository's
`.gitignore` before the command runs. `.beads/` needs no entry: the database
sits beside the checkouts, where no snapshot reaches it.

Start new work from `main` afterwards. The checkouts that were already beside it
stay plain git worktrees — jj is colocated in `main` and nowhere else — and so
does any checkout made from inside one of them. `main` is where the key is
worth pressing.

### A wrapper built by an older jclone

An older `jclone`/`jinit` put a full working copy at the wrapper root: jj's
`default` workspace, holding the files with `.beads` beside them, and `main` a
workspace of it. That is the shape the recipes no longer build, and it is the one
that gave a member package's relative `-c` a root copy to bind to. It cannot be
converted in place the way a git wrapper can — its checkout is where the new
shape's bare store belongs, and no command turns one into the other — so the way
across is a rebuild from the remote: `jclone` into the wrapper's name, and what
comes out is the shape `jinit` builds.

Three things have to be true first, because the rebuild keeps nothing the remote
does not have:

1. **The code is pushed.** Every branch with work of its own, and every checkout
   the wrapper holds besides `main` — a worktree whose branch was never pushed
   is a directory the rebuild loses along with the repository behind it.
   `git status` in each, then `git push origin <branch>`.
2. **The issues are pushed.** The database is not in git: it is `.beads` at the
   wrapper root, and `bd dolt push` is what puts it on the remote as
   `refs/dolt/data`. `bd dolt status` is how you see there is nothing left
   local; the rebuild recovers the database with `bd bootstrap`, which reads
   exactly that ref.
3. **`.beads/` and `.env` are in the repository's `.gitignore`.** The old
   wrapper needs both: its root is a checkout, so every jj command there
   snapshots what is untracked, and an `.env` is one commit away from being
   pushed. `.beads` is worse, because beads' own `.beads/.gitignore` ignores the
   database while deliberately leaving `config.yaml` and `metadata.json` to git,
   so those two are committed into the project's history and pushed with it. A
   repository whose seed predates those entries has to say it itself. The
   wrapper the rebuild builds needs no `.beads/` entry — the database sits
   beside the checkouts, where no snapshot reaches it — and none for the
   workspace directories, because jj leaves a nested workspace alone. `.env` it
   still needs: `main` is a colocated jj workspace there, and jj snapshots what
   is untracked in it.

Then:

```bash
cd ~/Projects
jclone git@github.com:you/thing.git thing-jj   # build it beside the old one
cd thing-jj/main && jj status && bd list      # look at it before you swap
cd ~/Projects
mv thing thing-bak
mv thing-jj thing
```

`jclone` ends with `rex window rename main`, which is a Rex window's business:
from a plain shell that one line is the only thing that fails. Renaming first
and cloning into the name works as well, and a `jclone` that refuses a directory
already holding files stops before it makes anything, so the old wrapper is
where it was. One that stops later leaves the directory it had made holding
part of a wrapper — the bare `.git` once the clone has landed, `.beads` if a
bootstrap got far enough to write it, a `setup` worktree if it stopped there, a
`main` worktree, and a `chore/setup` branch that outlives its worktree — because
nothing after the clone is undone.
Remove the directory before trying again.

Nothing that pointed into the old directory follows it across the rename: Rex
tabs and `ze` entries opened in `thing/main` resolve into `thing-bak`, and they
are the old repository — close them rather than type in them, and start again
from `thing/main`. The `-bak` wrapper is still a repository and still a beads
workspace, which is what makes it worth keeping until the new one has answered:
`bd list` shows the issues, `jj workspace list` shows the old wrapper's
`default` and `main`, and one `ctrl+space>n` makes a checkout beside `main`.
Delete it after that.

### Installing the recipes

fish looks a function up by file name in `~/.config/fish/functions`, so link the
four files from this clone into it:

```bash
ln -sf ~/.config/rex/rex-config/fish/functions/ginit.fish  ~/.config/fish/functions/ginit.fish
ln -sf ~/.config/rex/rex-config/fish/functions/gclone.fish ~/.config/fish/functions/gclone.fish
ln -sf ~/.config/rex/rex-config/fish/functions/jinit.fish  ~/.config/fish/functions/jinit.fish
ln -sf ~/.config/rex/rex-config/fish/functions/jclone.fish ~/.config/fish/functions/jclone.fish
```

`~/.config/fish/functions` already holds older copies of `ginit` and `gclone` on
this machine, from before they lived here; `jinit` and `jclone` are new, so
there is nothing of theirs to replace. A link replaces whatever copy is there,
so what fish runs is what this repository holds, and an update here is an update
there. Copying the four files in by hand works as well, and then keeping them in
step is yours to do. A new shell picks the file up, and `functions --details
ginit` prints which file a name resolves to.

## Options

Every option is optional; these are the defaults.

```lua
require("rex-config").setup{
  agent = "pi",                            -- agent started in the new tab
  agents = nil,                            -- the agent question's list; nil = { agent }
  agent_args = {},                         -- extra arguments before the prompt
  bead_prompt = "/brainstorming for bead {id}",  -- {id}, {title}, {branch}, {project}
  no_bead_prompt = "",                     -- the prompt question, with no bead
  base = nil,                              -- the base question's first row: nil =
                                           -- the project's own default, resolved;
                                           -- a string opens on that ref
  script = "/…/rex-config/new-work.sh",  -- new-work.sh beside init.lua (the default)
}
```

`script` is derived from where the module itself lives, so a clone beside Rex's
`init.lua` needs nothing here; set it only to run some other copy.

`agent`, `agent_args` and the prompts are what the new tab's command line is
built from, so `agent = "claude"` starts Claude instead of `pi` without any
other change. An unknown option is ignored with a warning rather than silently
kept — `bounds`, the old float's geometry, is one of those now: there is no
float to place.

`agents` is the list the agent question offers, in order. The question always
adds `(none)` after it — the answer that starts no agent — so that answer is not
something to configure, and an empty `agent` is refused. Leave `agents` unset to
be offered the one agent you configured and *none*, or set it to offer a choice;
`agent_args` travel to whichever agent is started.

The agent question opens on the one you used last. The flow remembers it in
`$XDG_STATE_HOME/rex-config/state` (`~/.local/state/rex-config/state` when
`XDG_STATE_HOME` is unset), a `key=value` file holding one `agent=<name>` line.
A single-choice pick cannot preselect a row, so the remembered name arrives as
the list's filter: the list narrows to that one row and `enter` takes it, which
is what makes the second launch of the same kind of work a bare `enter`. The
*(none)* answer is remembered too, as an empty value (`agent=`), so a launch
that started no agent is not followed by a question that offers the first name
again. The file is read tolerantly: missing or unreadable, no `agent=` line at
all, a corrupt line, and a name `agents` no longer offers all fall back to the
whole list, and a write that fails is never a reason to fail a launch. It is
written before the tab is made, so a launch that fails still counts as the agent
you chose. Nothing else is remembered — not the base, not the branch.

`base` is the base question's first row and nothing more. A string opens the
question on that ref, so `base = "@"` keeps the local-HEAD answer within reach;
leaving it unset follows the chain in [The base](#the-base). The other rows are
still there to pick, so the option sets the opening answer rather than pinning
it. There is no `false` any more: every row names a ref, and no answer asks the
VCS to choose one.

## The convention

A **project** is a repository. Rex has one session per project, labelled with the
project's name (`pmm-iris`), and inside it one tab per checkout: the user's
`main` tab in the main checkout, and one tab per branch in flight, labelled with
the branch name exactly as it was answered (`bug/58h`).

- The session is found by its **label only**. A session called `pmm-iris-2` is
  not the project's, and nothing scans terminal directories or renames a session
  to guess.
- The main checkout is never a target: every tab is created in the project's
  session with the main checkout as its starting directory, and `bd` is always
  run there, which is where the database is reachable.
- The branch question names a branch; there is no list of existing ones to
  switch to. A name nobody has is created from the base, and a name that
  already exists as a branch is attached — the tab gets the existing branch's
  checkout beside `main`, never a second branch of the same name.
- Pressing the key twice for the same branch selects the tab that is already
  there. One tab, one checkout, one claim.

## Failure behaviour

- Not a git worktree, not a jj workspace, not a wrapper's bare root, or no beads
  database: no question is asked; the error names the directory.
- A jj or git that cannot run, or hangs: the error names the tool, and — for
  one that is not installed — the floor it has to meet, because a missing jj
  must not read as a plain git repository.
- Cancelling a question (`esc`): nothing is made and nothing is logged. Every
  question cancels the whole flow, because there is no half-answered launch to
  fall back on.
- A question that cannot be asked: the error names the question and the reason
  (`timeout`, `busy`, `no_client`, `unsupported`, `failed`), so a prompt that
  was broadcast to an app that is not there reads differently from one that
  timed out.
- A branch name git refuses: the error carries `git check-ref-format`'s own
  words, and nothing is created. Start the flow again with a name you like.
- A worktree name holding a `/`, or one that is `.` or `..`: refused by name,
  with what to do about it, rather than a checkout somewhere unexpected.
- A worktree name whose directory this project already has: the error names the
  checkout that is there and where it lives.
- The bead cannot be claimed: the flow stops before a tab is made, naming what
  `bd` said, so an agent never starts on a bead that is not its own.
- The fetch fails (offline, a remote that is gone, a credential prompt): one line
  says the branch starts from the base as it is, and the work starts anyway. A
  fetch is a freshening, not a precondition.
- The create fails (a bad ref, a failing VCS): its output stays in the tab, the
  agent is not started — it never starts in the wrong directory — and you are
  left in a login shell in the main checkout. The bead stays claimed, since the
  tab is there too; `bd unclaim <id>` releases it.
- The jj workspace was made and the bookmark was not: the line says the
  workspace exists where it is, and names `jj bookmark set <branch> -r @` as the
  command to run in it. Nothing is lost but the naming.
- `jq` is missing: the bead rows cannot be read, and the error says so before any
  question is asked. It names `jq` and the `PATH` it was looked for on, not a
  directory — the directory is the other error of that same read, the one that
  says where the ready beads could not be read from.
- The tab was made but the app could not be switched to it: the error says the
  tab was created and names what failed. The tab is still there.
- The tab could not be made at all: the error names what Rex said, and — since
  the bead was already claimed before the tab — how to hand the claim back
  (`bd unclaim <id>`).

## Layout

```
~/.config/rex/rex-config/
  init.lua        the module: options, the action, the six questions, the session
  new-work.sh     the four lookups it runs through your login shell
  fish/functions/ the four recipes, linked into ~/.config/fish/functions
  test/           lua and bash tests, run with `bash test/run.sh`
  docs/           the designs this was built from
```

`new-work.sh` is not a picker any more: it prints the ready beads' rows, a
bead's derived branch name, a bead's text, and the base chain, and `init.lua`
asks the questions. `beads`, `branch-default`, `bases` and `preview` are the
four verbs — the module runs the first three, and `preview` is there for reading
one bead by hand — and the listings take saved tool output (`--bd-json`,
`--base-refs`), so they can be run by hand against a fixture.

## Tests

```bash
bash test/run.sh
```

The Lua tests stub the `rex` global — including `rex.ui`, whose answers a test
scripts one question at a time — so they need no Rex server: `action_test.lua`
walks the whole flow, from a cancelled question to a tab that could not be made,
and `pure_test.lua` pins the helpers and the tab's argument contract. The shell
tests read saved tool output instead of asking `bd` or the repository,
`shapes_test.sh` builds every fixture recipe with real git and jj, and
`wrapper_test.sh` runs the tab's own wrapper for real under `sh` and `dash`,
with recording stand-ins for git and jj and a stand-in agent. One of the suites
greps the files this plugin installs for the words of the tool it replaced, so
a leftover sentence cannot come back as documentation.

The one thing no test can reach is the prompts themselves: they are drawn by the
app, and `rex do -e` cannot drive them (a prompt outside an action's run is
reported as `unsupported`). `rex do work_new` from a project session, answering
the six, is the check that covers it.
