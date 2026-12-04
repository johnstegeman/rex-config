# The bare-root wrapper: no second working copy at the wrapper root

Bead: `rex-config-2zt` — *jclone wrapper's duplicate copy hijacks vitest's relative `--config`
(workspace member suites fail)*.

## Intent and why

`jclone` builds a jj wrapper by running `git clone <remote> .` at the wrapper root, so `<dir>` ends
up holding **a full working copy of the repo**: `vitest.config.ts`, `package.json`, `bun.lock`, the
lot. `main` beside it is a second copy. Any tool that walks upward from inside `<dir>/main` can bind
to the root's copy — and one did. In `pmm-iris`, a workspace member's `test` script is
`vitest run -c ../../vitest.config.ts`; run from `main/packages/logging`, vitest loaded
**`<wrapper>/vitest.config.ts`** and died with `Cannot find package 'vitest'`, because the wrapper
root has no `node_modules`. `mise run test:packages` — one of that repo's CI gates — fails locally
for every `jclone` user, and passes in a plain clone.

The defect is structural, not vitest's: the wrapper root is a duplicate checkout, so anything that
searches upward can find the wrong file. The fix is to stop building a duplicate checkout. The git
twin already does: `ginit`/`gclone` put a **bare** `.git` at the root, so nothing is checked out
there, and `main` is the only working copy.

**So the wrapper shape becomes the git wrapper's shape, for jj too.** The archived jj-era shape is
not what returns: that one had no git layer, a sparse-cleared `default` and a `root()` parking. The
2026-12-03 design
(`docs/superpowers/specs/2026-12-03-vcs-agnostic-new-work-design.md`, "wrapper / base checkout" and
"The main checkout, and where a new directory goes") is **partially reversed**: `default` no longer
sits at the wrapper root holding the clone's files. It is reversed in favour of the git side's shape,
not in favour of the archived one — one derived rule still serves both VCSs, which is exactly what
2026-12-03 was buying.

## The shape

```
<dir>/.git            bare. The ONE git store. No tracked files at the root, no .jj here.
<dir>/main/           git worktree of that store + colocated jj workspace (.git gitfile, .jj)
<dir>/<name>/         sibling: `jj workspace add --colocate`, which makes the git worktree and
                      the jj workspace in one step, off the same store
<dir>/.beads          recovered by bd bootstrap (jclone) / bd init (jinit), 0700
```

Verified end to end in a throwaway `/tmp` fixture (jj 0.47.1, git 2.54.0):

- `git init --bare -b main .git`, seed via `git worktree add --orphan`, `git worktree add main main`
- `cd main && jj git init --colocate` → `main/.git` stays a **gitfile** into
  `<dir>/.git/worktrees/main`; `main/.jj` appears beside it; `main/.jj/repo/store/git_target` reads
  `../../../.git`
- `jj workspace add --colocate ../feat-x` → "Created Git worktree for the new workspace"; `feat-x`
  gets its own `.git` gitfile and `.jj`
- `git status` works inside `main` and inside the sibling; `git worktree list` at the root shows
  bare + `main` + siblings, which is what the flow's listing already reads
- `jj bookmark track main@origin` and `jj git fetch --remote origin` work from `main`
- `jj` at the root answers "no jj repo in ." — the root is not a jj workspace at all

Colocation in `main` is required, not optional: work happens directly in `main`, so `git` has to
work there. `jj git init --git-repo ../.git` alone would back `main` with the root's store *without*
colocation and `git status` inside `main` then fails with "must be run in a work tree". Colocation
is how both work at once.

## Goals

- `jclone` of a JS-workspace repo (root `package.json` with `workspaces`, root `vitest.config.ts`,
  member `test` scripts using a relative `-c`) can run `cd <dir>/main && bun run --filter '*' test`
  with every member suite passing.
- `jinit` builds the same shape for a fresh remote.
- `test/jclone_test.sh` and `test/jinit_test.sh` cover the new shape and the regression.
- The wrapper's existing contract survives: `<dir>` is the git repo the flow reads, `<dir>/main` is
  main's checkout, `.beads` is at the wrapper root and recovered by `bd bootstrap`, no hook or
  install runs on clone.
- The reversal is written down (this document, plus the `jclone`/`jinit` headers).

## Non-goals

- Converting an existing wrapper **of this flow's old jj shape** in place. The person re-clones their
  projects by hand. (A git wrapper does convert in place to the new jj shape, because both shapes now
  hang off a bare root — that is documented, not a new verb, in `README.md`.)
- Any change to `pmm-iris`. Its relative `-c` is legitimate; the wrapper stops producing a file for
  it to bind to.
- A warn-only detector ("this repo has workspaces, careful").
- Changing `gclone`/`ginit`. They already build this shape; they change only if an assertion in this
  work turns out to hold them to something they do not do.

## Anti-goals

- A wrapper root that is still a checkout of the repo. Sparse-clearing the root (the archived
  jj-era shape) would stop most upward searches by leaving the files unmaterialized, but it keeps
  the root a working copy with an index: a tool that reads the index still sees the repo's files
  above `main`, and the root stays a thing that has to be kept out of snapshots. The bare root
  removes the class rather than the symptom.
- Two git stores for one wrapper. One bare `.git` at the root; `main`'s and the siblings' `.git` are
  gitfiles into it.
- A wrapper whose jj operations have to be told to skip a workspace named `default`.

## Decisions

**One git store, bare, at the root.** `jclone` keeps `git clone --bare` (parity with `gclone`:
`--bare` into `.git`, then `remote.origin.fetch`, `git fetch origin`, `git remote set-head
origin --auto`). Nothing is ever checked out at the root again, so there is nothing for an
upward-searching tool to find and nothing vitest can hijack.

**`main` is a git worktree first, then a colocated jj workspace.** `git worktree add main main`
(plain git, before any jj repo exists in the wrapper — there is no jj state to corrupt at that
point), then `builtin cd main; jj git init --colocate`. jj answers its cosmetic warning here
("Initialized a new colocated jj repo inside a Git worktree", plus a hint about `jj workspace add`);
it is expected and kept. Nothing downstream changes because of it, and filtering a tool's warning
out of a clone's output is worse than printing it.

**The main workspace is named `main`, not `default`.** After `jj git init --colocate`, the workspace
is jj's `default`. `jj workspace rename main` (jj 0.47 has it; it renames the current workspace)
makes `jj workspace list` read like `git worktree list`: the checkout named `main` at
`<dir>/main`. The flow does not key on workspace names today, so this is parity, not a fix.

**Siblings are `jj workspace add --colocate`.** Unchanged from today's create step in `init.lua`
(`jj workspace add --colocate --name <name> <path> [-r <ref>]`, then `jj bookmark create` in the new
workspace). jj makes the git worktree itself, off the root's store.

**`bd` still runs at the wrapper root.** A bare root cannot be bootstrapped in place, so `jclone`
copies `gclone`'s dance exactly: a throwaway `git worktree add -b chore/setup setup`, `cd setup;
bd bootstrap --yes`, `builtin cd ..`, `chmod 700 .beads`, then `git worktree remove setup` and
`git branch -d chore/setup`, and only then `git worktree add main main`. `jinit` keeps `bd init
--skip-hooks --skip-agents` at the root, as `ginit` does (a bare root is where `ginit` runs it
today). The `main carries no .beads of its own` assertion stays in both tests.

**jj owns the refs of a jj wrapper.** In `jclone`, after `jj git init --colocate`, the tracked
bookmark is jj's to set — `jj bookmark track main@origin` run in `main` (today it runs at the root).
In `jinit`, the seed is pushed by jj: `jj git push --bookmark main` from `main` after the colocated
repo exists, then `jj bookmark track main@origin`. The orphan-worktree seed commit itself is plain
git, made before any jj repo exists.

**The jj repo lives inside `main`.** `<wrapper>/main/.jj/repo` is the one jj repo, its store reaching
the root's git store through `main/.git`. There is no alternative that keeps the root bare — jj has no
bare repository, and a `.jj` at the root means a workspace at the root. The consequence is noted in
both headers and in `README.md`: removing `main`'s worktree (`git worktree remove main`, a
`git clean -xdf` in `main`) takes the jj repo and every sibling's workspace registration with it.
Nothing in this change removes a workspace, so nothing has to guard against it yet.

**`jclone` ends with the caller in `<wrapper>/main`.** `gclone` already does (`builtin cd
$wrapper/main` before the rename), and the new root is a directory where every tool refuses: jj says
no jj repo, git says bare. The rename to `main` is the last thing either recipe does.

**`init.lua` gains one rule, and it takes two edits.** At a bare root with `main/.jj`, the flow today
would decide `vcs: git` (no `.jj` here; git says bare) and create new directories with `git worktree
add` into a repo jj owns. The person starts from inside `main` in practice, so this is a hazard, not
a daily path: when the decided root is a bare git repo, detection asks jj **inside `<root>/main`**
(`jj workspace root`, as a stub-able exec, not a filesystem read) and answers jj when jj names a
workspace there; the create path then uses `jj workspace add`.

The second edit is forced by the first: `project_for` runs `jj git colocation enable` in the root
whenever the decided vcs is jj and git could not name a toplevel (`init.lua`'s `git_blind`), and at a
bare root git exits 128 — so the rule alone would fire a conversion on a directory that is not a jj
workspace, and jj answers `no jj repo in "."`. The conversion therefore runs only when jj's own
answer came from the probed directory; the wrapper root is not a jj workspace and there is nothing
there to colocate.

Everything else in `init.lua` — `base_dir`, `main_dir`, the "working tree that holds a checkout
named `main`" derivation — already answers correctly for this shape: the git listing at the root is
`bare`, so `base` is the wrapper, `main` is `<wrapper>/main`, and a new directory is a sibling.

## What changes, file by file

- `fish/functions/jclone.fish` — rewritten to the shape above; header records that this partially
  reverses the 2026-12-03 decision and why (the 2026-12-03 rationale, "parity with the git
  wrapper, so one derived rule serves both", is now better served by the git wrapper's actual shape).
- `fish/functions/jinit.fish` — rewritten to the same shape: bare `.git`, orphan-worktree seed,
  `git branch main`, `git worktree add main main`, `jj git init --colocate` in `main`,
  `jj workspace rename main`, `jj git push --bookmark main`, `jj bookmark track main@origin`,
  `bd init` at the root, `rex window rename main`. The nest-refusal guard, the dolt-remote
  normalization and the "bd init did not create `<wrapper>/.beads`" belt-and-suspenders check are
  kept as they are. The closing summary's lines change (no `default` at the root).
- `fish/functions/gclone.fish`, `fish/functions/ginit.fish` — unchanged, expected.

- `README.md` — its wrapper sections describe the shape this change removes: the `jinit`/`jclone`
  recipe rows, the git-vs-jj comparison (the jj wrapper's root is `default` holding the files), the
  "converting a git wrapper to a jj wrapper" section (which argues from the two roots differing — they
  no longer do, and `cd main && jj git init --colocate && jj workspace rename main` on a `gclone`
  wrapper produces this shape), and the "`ginit` needs git 2.42, nothing else here does" line, which
  stops being true once `jinit` seeds through `git worktree add --orphan`.
- `init.lua` — the detection rule above and the conversion exemption it forces, each with a comment
  naming the shape and the hazard.
- `test/jclone_test.sh`, `test/jinit_test.sh` — rewritten assertions (see below).
- `docs/superpowers/specs/` — this document.

## Tests

`test/jclone_test.sh`:

- Shape: `<dir>/.git` is a working-tree-less bare repo (`--is-bare-repository` = `true`); `<dir>/.jj`
  does **not** exist; `jj` at the root names no repo; the only entries at the root are `.git`,
  `main`, `.beads`.
- `jj workspace list` names `main` at `<dir>/main` and nothing at the root.
- `main/.git` is a gitfile into `<dir>/.git/worktrees/main`, so `main`'s git dir is the root's store;
  `git status` in `main` works.
- main's working copy sits on the remote tip; `main/README.md` exists; `main` tracks `main@origin`
  and both the local and remote bookmarks exist.
- `.beads` at the root, 0700, `sync.remote` = the git remote, `dolt_database` = `beads`;
  `main` carries no `.beads`; `bd bootstrap --yes` logged once, at the *setup* worktree the way
  `gclone_test.sh` logs it; no `setup` worktree or `chore/setup` branch left behind.
- `rex` got `window rename main`; `project_for` on the wrapper root says jj / base = wrapper /
  main = `<wrapper>/main` / sibling for a new directory, and asks for no conversion (no
  `jj git colocation enable`, no notice line).
- The regression, default path: the fixture remote gains a root `vitest.config.ts` and a workspace
  member `packages/logging` whose `test` script is `vitest run -c ../../vitest.config.ts`. The
  assertions that fail today: `<wrapper>/vitest.config.ts` does not exist, `<wrapper>/package.json`
  does not exist, and the wrapper root carries no tracked files at all (`git -C <dir> ls-tree -r
  --name-only main` is the only listing, and nothing is checked out at the root).
- The regression, opt-in: `REX_TEST_REAL_BUN=1` runs the member's actual `test` script with real
  `bun` when it is on `PATH`, inside `<wrapper>/main/packages/logging`, and requires exit 0 —
  the same shape as the existing `REX_TEST_REAL_BD=1` pass. Off the default path because it needs
  node/bun and a real `vitest` install.

`test/jinit_test.sh`: the same shape assertions against a fresh remote (bare `.git` at the root, no
`.jj` at the root, `main` a colocated workspace named `main`, seed pushed and `main@origin` tracked,
`.beads` at the root, no `.beads` in `main`, no `setup` worktree left behind), plus the nest-refusal
and usage cases it already has.

## What is left to the builder

- Exact flag order and idempotence details of each function: where each step `cd`s, which steps use
  `builtin cd`, and the guard after every mutation (`or return 1`), following the existing style —
  every one of these functions is a straight line of guarded steps.
- The exact cleanup `gclone` performs around its throwaway `setup` worktree (it removes the branch as
  well as the worktree); mirror it, and keep the test assertion that nothing is left behind.
- Whether `bd init` at a bare root that already holds a colocated jj workspace in `main` still
  derives `sync.remote` from git origin — verify against real `bd`; the `bd init did not create
  <wrapper>/.beads` check stays either way.
- Which fixture pins the `init.lua` rule. `detect_test.lua` and `project_test.lua` are pure Lua over
  stubbed exec results, so a probe that is an exec (`jj workspace root` run in `<root>/main`) fits
  them; a filesystem `test -d` would not. `test/shapes_test.sh` builds only the git bare wrapper, so
  nothing there exercises the jj branch today.
- Word choice in the two function headers and the summary lines each function prints.
