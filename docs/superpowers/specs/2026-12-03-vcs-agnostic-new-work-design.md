# rex-config: a VCS-agnostic new-work flow (git or jj, no worktrunk)

**Date:** 2026-12-03
**Status:** design approved in conversation (2026-12-03); bead `rex-config-826`
**Owner:** John Stegeman

## Intent

`ctrl+space>n` takes a bead, makes a branch, makes a checkout and starts an agent. Today every
step of that is worktrunk's: `wt switch --create` in the tab, `wt list --format=json` to find the
main checkout, `wt`'s post-start hooks to install, and a git-only idea of what a wrapper is. A
developer who uses jj cannot use the flow at all, and a developer who uses neither worktrunk's
layout nor its hooks has to know why.

Two things changed under it. jj exists on this machine and in this workspace's sibling repo
(`pi-rex` already ships `packages/pi-vcs`, which detects and mutates both VCSs agent-side), and
mise took over tool and dependency installation for the repos that care — which was the only job
worktrunk still had that git cannot do.

So: the flow detects git or jj and makes the right choice with **no configuration in any repo**,
`wt` leaves the code and the docs, and the same verb contract that `pi-vcs` implements in
TypeScript is implemented here in Lua. The result is one flow that works from a git wrapper, a
linked git worktree, a plain git repo, a jj colocated wrapper, a jj workspace, and a
non-colocated jj checkout.

## What the human decided

1. **worktrunk goes.** Its only remaining job — running a repo's setup hooks on create — is
   mise's, and mise does it for repos that declare it.
2. **The flow runs no setup of its own.** It creates a checkout and hands over. No install
   steps, no copying `.env` files, no `.worktreeinclude`. A repo that needs preparation says so
   in its `mise.toml`; that is the whole policy. (The tab flow and `pi-vcs` differ here on
   purpose: `pi-vcs` provisions a copy from its lockfiles because it hands the copy to an agent
   that will run a gate immediately.)
3. **All five children of the epic land together**: detection, the git path without worktrunk,
   the jj twin, the four init/clone recipes, and tests + README + shared fixtures. Teardown is
   **decided**, not built, once the first jj test passes.
4. **The four recipes are versioned here.** `ginit.fish` and `gclone.fish` currently live in
   `~/.dotfiles` and are installed into `~/.config/fish/functions`; `jinit`/`jclone` come back
   with them. All four live in this repo, and the README gains an install step as part of
   installing rex-config.

## Goals

- One place answers `{vcs, root, base}` for any checkout shape, with no configuration, env var or
  README step, and every other code path reads that answer.
- Creating work produces a branch **and** a checkout at a directory chosen before creation, in
  both VCSs; an existing name is attached, never duplicated.
- In a jj checkout only jj mutates VCS state; git is read-only there.
- The Lua detection and `pi-vcs`'s TypeScript detection cannot silently disagree, because both
  assert against one shared fixture of checkout shapes.
- `bash test/run.sh` is green with git and jj both exercised; no test silently skips.

## Non-goals

- Provisioning or any setup step in the tab flow (decision 2).
- New lockfile ecosystems in `pi-vcs`'s provisioning table (it stays
  npm/pnpm/yarn/bun/uv; cargo, go and maven fetch their own dependencies at build).
- Reviving dojjo, or the jj-only prose that the archived era produced.
- Teardown implementation. Its decision waits for the first passing jj test.

## Anti-goals

- **Two answers to "where is `main`".** The tab and an agent disagreeing about `base` is the
  failure this design exists to prevent.
- **A degraded mode.** An old jjw, a failed colocation, a missing binary: each is a loud error
  naming the remedy, never a quiet fallback to the other VCS or to "no worktree".
- **An unversioned prerequisite.** A flow whose recipes live outside the repo and whose tests
  fail with `Unknown command`.
- **Reading a destination out of a tool's reply.** The path is computed from the answer to
  `{vcs, root, base}`, so a failed or unparsable create cannot start an agent in the wrong
  directory.

## Constraints (measured, not assumed)

All of the following were reproduced on jj 0.47.1, git 2.x and mise 2026.11.14.

| probe | result |
|---|---|
| `jj workspace root` outside a jj repo | exit 1 |
| `git --no-optional-locks rev-parse --show-toplevel` outside a git repo | non-zero |
| `jj git colocation enable` on a non-colocated repo | works, idempotent, history and a dirty `@` survive |
| `git check-ref-format --branch` in a colocated jj checkout | works; stricter than jj's bookmark parser |
| `jj workspace add --colocate --name B ../dir -r <ref>` | creates the workspace and its git worktree |
| `jj bookmark list --all-remotes -T 'json(self)'` | one JSON object per bookmark, `remote` on remote rows |
| `jj workspace forget` on a dirty workspace | **does not refuse** — the dirty guard is ours to run |
| `git worktree remove --force` + `prune` from the workspace | prune must run from the main worktree; the workspace is already gone |
| `mise deps` with a provider declared in a *global* config | provider anchors to the global config root and is inactive in a project |
| mise's npm provider | `Command: npm install` (non-frozen), inactive without `package-lock.json` |
| `[deps.*]` in a directory mise has not trusted | refused: "Config files … are not trusted" |

Floors: **jj 0.47**, **git 2.28** (the recipes use `git init -b`, and every git read is spelled
`--no-optional-locks`). mise is not a floor — no repo is required to use it.

**One rule about the flag.** Every git invocation the flow makes carries `--no-optional-locks`,
including `check-ref-format --branch` and `for-each-ref`. There is no list of exceptions to keep
right: in a colocated jj checkout git may never take a lock, and the flag is a global option that
costs nothing where it is not needed.

## The contract

Detection is the whole foundation. It is the same contract as
`pi-rex/packages/pi-vcs/fixtures/CONTRACT.md`, and that document is the API; this section records
what this repo reads from it.

### Three states, no configuration

| jj root | git root | state | what the flow does |
|---|---|---|---|
| — | yes | plain git | git backend; nothing to fix |
| yes | yes (same root) | colocated jj | jj backend for every mutation, git for reads only |
| yes | — | non-colocated jj | `jj git colocation enable` once, one-line notice, re-probe |

"When there is a `.jj`, only jj mutates": commits, bookmarks, the index, workspace registrations.
`git fetch` in a colocated jj checkout is a git mutation and is not allowed there; `jj git fetch`
is. A jj probe that fails over a `.jj`, or a jj missing from the machine, is a loud error — never
"this is git".

### `base`, and why the obvious rule is wrong

`base` is a **directory**, never a revision: where `main` lives. It resolves in this order (from
the contract):

1. the **primary checkout** — the main worktree of the common git dir, i.e. the first entry of
   `git worktree list --porcelain`, which carries a `bare` line when that main worktree is a bare
   repository. In a jj checkout the primary workspace plays this part, so a secondary workspace is
   based on the primary and never on itself.
2. a directory at `<root>/main`, or a jj workspace named `main` — the wrapper layout.
3. otherwise `root` itself.

Rule 1 before rule 2 is deliberate and is a correction to the epic's prose, which named only the
`<root>/main`-else-`<root>` form. In a linked worktree (`rex-config/feat-826`, `root` = the
worktree) `<root>/main` does not exist, so the simple rule makes the feature worktree its own
base. Rule 1 answers the primary checkout, which is the sibling `main`.

Ranges never come from `base`; they come from the VCS's own merge-base question.

### The other fields

`dirty` (git `status --porcelain`, jj `diff --from @- --to @ --name-only`) is not this flow's
business today, but the teardown guard will need it and the shared fixture asserts it.
`notices` — one line per state change a call made — is printed in the pane: exactly one line when
a non-colocated checkout is converted, none otherwise. `worktree` and `branch` are local to a
repo's own consumers and are not part of the shared contract.

### How far detection's refusals go

The three states are the whole state machine, but not the whole of `pi-vcs`'s `detect`. This pass
adopts the refusals that keep an agent out of the wrong directory, and states the rest as out of
scope rather than discovering it later:

**In scope** — a failed jj probe over a `.jj` (a broken `JJ_CONFIG`, or jj missing entirely) is a
loud error carrying jj's own stderr, never `{vcs: "git"}`; a bare start point is refused unless
the worktree listing resolves it (a bare wrapper root is one the flow is started from, and its
own first record is the repository the checkouts hang off); a probe that could not run at all
(127, 124) is not a "no".

**Out of scope, with the divergence named** — the parent-`.jj` second notice (a `.jj` above the
checkout that makes git see a repository the checkout is not in), the nested-checkout refusal (a
`.git` between the jj root and the probe directory), and the disagreement check between the two probe
roots. None of those shapes is in the six shared recipes; a flow that refuses more than it must is
worse than one that reports what it found.

### Names
A name becomes a directory name by replacing `/` with `-` (`feat/x` → `feat-x`). Validation stays
`git check-ref-format --branch` in **both** VCSs: it works in a colocated jj checkout and is
stricter than jj's own bookmark parser, so a name git accepts is a name both accept.

## The verbs, per VCS

| concern | plain git | jj |
|---|---|---|
| create | `git worktree add -b B <path> <ref>` | `jj workspace add --colocate --name <dir> <path> -r <ref>`, then `jj bookmark create B -r @` **run in the new workspace** |
| attach an existing name | `git worktree add <path> <branch>` | `jj workspace add --colocate --name <dir> -r <bookmark>` |
| wrapper / base checkout | `git worktree add main main` | `jj workspace add --colocate main`, with `default` left at the wrapper root by `jinit` — parity with the git wrapper, so one derived rule serves both |
| list | `git worktree list --porcelain` | `jj workspace list -T '<name>\t<root>\n'` |
| fetch | `git fetch <remote>` | `jj git fetch --remote <remote>` |
| remove (deferred) | `git worktree remove --force` + `prune` from the main worktree | dirty guard, then `jj workspace forget` + remove the directory |
| setup | none (mise's business) | none (mise's business) |

### The main checkout, and where a new directory goes

**`base` is not always a place you can work.** In this repo's own shape — the one `ginit` builds —
the primary worktree is bare: `git worktree list --porcelain` names `<wrapper>` with a `bare` line,
`--is-bare-repository` answers `true` there, and `pi-vcs` reports that as `base` on purpose (its
`status.ts` asserts it). A bare directory has no working tree.

So the flow carries one more value, derived from `base` with no extra probe:

| base | main checkout | a new directory |
|---|---|---|
| a working tree with no checkout named `main` under it (plain repo, linked worktree, a jj checkout) | `base` | `dirname(base)/<sanitized>` |
| a working tree that holds a checkout named `main` — the colocated jj wrapper `jinit` and `jclone` build, whose `default` workspace sits at the root | `<base>/main` | `<base>/<sanitized>` |
| a bare wrapper | `<base>/main`, whether or not it exists yet | `<base>/<sanitized>` |

The `bare` line in the listing detection already ran is what decides. Repo-level work — the `bd`
ask, a fetch — runs in the **main checkout**, which is what `project.main` is today and why
`main/.beads/redirect` resolves the wrapper's database.

**The path is known before creation.** The new directory is the sibling of the main checkout, and
it is computed from the detection answer and passed explicitly: nothing is parsed out of a create's
reply, so a create that fails cannot start an agent somewhere else, and "blank path means the tool's
own template" disappears from the UI.

The shared fixture has **no bare-wrapper shape**, so neither suite would have caught this. `pi-rex-xfks`
asks for that shape (and for an explicit checkout field) in a later change; if it lands sooner, this
whole derivation collapses into one field and the pin moves.

### jj semantics worth naming

Three things in the jj column are deliberate and must not be read as drift from git's:

- **The workspace name is the sanitized directory name**, never the branch: the name is what
  `jj workspace list` prints and what a later `jj workspace forget` takes, so it has to agree with
  the directory a human sees. The branch lives on the bookmark.
- **The bookmark is created in the new workspace, on `@`.** `jj workspace add -r <ref>` puts the
  workspace's `@` at a new empty commit on top of `<ref>`, and the bookmark on that empty commit is
  jj's analogue of "this worktree is checked out on branch B": the work you do there lands under
  the bookmark. Git's `worktree add -b B <path> <ref>` names `<ref>` with B and checks it out; jj
  never writes to a commit you did not make, and its `@` always sits on top. Both end with "work
  here belongs to B".
- **`--name` is always passed**, in both create and attach, so no name is ever inferred from a
  path by the tool.


## What changes, file by file

| file | today | after |
|---|---|---|
| `init.lua` `M.project_for` (~763) | `git rev-parse --git-common-dir`, then `wt list --format=json` | the three-state probe; `{vcs, root, base}`, verified driver `--no-optional-locks`, notices returned for printing |
| `init.lua` `M.main_worktree` (~55) | parses worktrunk schema 2 and schema 1 | deleted: `base` comes from the detection answer |
| `init.lua` `switch_takes_path` (~946) | probes `wt switch --help` for the experimental `--path` | deleted |
| `init.lua` tab wrapper (~457–520) | `git fetch` + `wt switch --create --base --path`, then `jq` the reply for the path | `git fetch` + `git worktree add -b` (git) / `jj git fetch --remote` + `jj workspace add --colocate` (jj); the path is passed in, so no reply is parsed |
| worktree question (~1373) | blank = worktrunk's `worktree-path` template | blank = the sanitized branch; the absolute sibling of the main checkout is always passed |
| `init.lua` `branch_problem` (~925) | `git check-ref-format --branch` | argv gains `--no-optional-locks`; the validation itself is unchanged — verified in a colocated jj checkout |
| `new-work.sh` bases (~178–260) | `git for-each-ref` + `origin/HEAD`; a `base = false` row meaning "worktrunk's default" | git: unchanged minus that row; jj: `jj bookmark list --all-remotes -T 'json(self)'` |
| preflight / requirements | `wt` ≥ 0.82, `jq`, `bd`, agent | `jj` ≥ 0.47 for a jj project, git ≥ 2.31 (`rev-parse --path-format`), `bd`, agent; `jq` only for bead rows |
| tab UI labels and messages | "worktrunk's default", `wt switch … failed` | what the flow does: "starts from <ref>", "could not create the workspace…" |
| `gclone.fish`, `ginit.fish` | `git clone --bare`/`git init --bare`, seed `.config/wt.toml` + `.worktreeinclude`, `wt -y switch main` | move into this repo; `git worktree add main main`; seeds no hook file and no `.worktreeinclude` |
| `jinit.fish`, `jclone.fish` | do not exist | written from the archived tests and spec in `docs/archive/jj-era/` (the functions themselves were never in `8cf9eb3`): colocated wrapper with `default` at the wrapper root and `main` as a sibling workspace, no dojjo, no `jws` |
| `test/ginit_test.sh`, `gclone_test.sh` | read the function from `~/.config/fish/functions`, require `wt` | read it from this repo (fail if missing), assert the plain-git argv |
| `test/wrapper_test.sh` | asserts `wt switch` argv and jq parsing | asserts the chosen argv per VCS, and that the path was known before creation |
| `test/fixtures/wt-list.json` | the worktrunk listing fixture | retired |
| `test/fixtures/vcs-shapes.json` + `CONTRACT.md` | absent | vendored from `pi-rex` at pin `3a046a7` (sha256 `908bfb44…64bf`), with a new `test/shapes_test.sh` |
| `README.md` | "worktrunk owns the worktree", requirements table, the 0.82 `--path` paragraph | one paragraph per VCS, no tool matrix, the install step for the four fish functions, the mise policy |

`~/.config/worktrunk/config.toml` stops mattering: its `worktree-path` template was the only
reason worktrees landed inside the wrapper, and explicit paths replace it. `pi-rex`'s own
`.config/wt.toml` and `.worktreeinclude` are deleted in `pi-rex-0qhx`.

## The shared fixture, vendored at a pin

`pi-rex/packages/pi-vcs/fixtures/vcs-shapes.json` describes six shapes as **recipes** — the argv
sequences that build them — plus an `expect` block per shape, because a checkout cannot be
committed as data. This repo vendors that file and `CONTRACT.md` beside it, with the pin and
sha256 recorded in a comment, and:

- a test that the vendored file still hashes to the recorded value (catches a divergent copy the
  moment either side bumps);
- `test/shapes_test.sh` that builds every shape in its own temporary parent with real git and jj
  and asserts this repo's detection reports the expected `{vcs, root, base}`, the expected number
  of notices, and (for the non-colocated shape) that git resolves the same root afterwards;
- an opt-in `REX_TEST_FIXTURE_FETCH=1` that re-fetches the file from `pi-rex` at the pin and
  diffs, so a bump is a deliberate act rather than a silent drift.

Vendoring rather than fetching is a deliberate call: `bash test/run.sh` must stay green offline,
and the recorded checksum still gives the divergence alarm the contract asks for. The pin is
`3a046a7` for as long as the vendored file is that one; a bump mid-implementation is allowed if
`pi-vcs` gains the bare-wrapper shape, and the checksum is what makes the bump visible.

## Provisioning and mise

The flow installs nothing. `pi-vcs` provisions a copy from the lockfiles it finds, because it
hands the copy to an agent that will run a gate immediately; the tab flow does not, because a
human is about to work in the checkout and will run something that installs.

Delegating provisioning to mise was considered and rejected, on measurement:

- a `[deps.*]` provider declared in a global config anchors its sources to that config root
  (`sources: ~/package-lock.json`), so it stays **inactive** in a project — mise cannot be
  switched on from the machine for third-party repos, only declared per repo;
- mise's npm provider runs `npm install`, not `npm ci`: it can rewrite a lockfile, which is
  exactly what `pi-vcs`'s frozen walk refuses to do;
- `[deps.*]` in a directory mise has not trusted is refused outright — and every fresh worktree
  is a new, untrusted path.

So there is one provisioning mechanism (`pi-vcs`, frozen, configless) and mise owns the toolchain
and the gates. The policy statement, shared with `pi-rex`: **gates go through `mise run`, and mise
installs; a repo adopts mise before its hook file is deleted.** For a repo that declares no
provider and no lockfile, nothing is installed, and that is a complete answer rather than a
failure — cargo, go, gradle and make fetch their own dependencies at build time.

The regression accepted on purpose: worktrunk ran a repo's setup inside the new worktree on
create, and nothing does now until something runs `mise`. A fresh workspace can therefore start an
agent whose gate has no `node_modules` yet. That is the cost of one policy instead of two.

## Tests

- `test/shapes_test.sh` — the shared fixture, all six shapes, real git and real jj; the vendored
  checksum; the opt-in refetch.
- `test/wrapper_test.sh` — the argv chosen per VCS for create, attach and fetch; the path being
  known before creation; the failure paths (create failed → no agent, and a message naming the
  step).
- `test/ginit_test.sh`, `test/gclone_test.sh`, `test/jinit_test.sh`, `test/jclone_test.sh` — the
  four recipes, read from this repo, with `bd` stood in for by default and a real-`bd` opt-in.
- `test/branch_test.sh` — the base rows: `git for-each-ref` on git, `jj bookmark list
  --all-remotes` on jj, and no "worktrunk's default" row in either.
- Whichever Lua suites touch `project_for`/`main_worktree` — retargeted at detection, with a
  `--no-optional-locks`-spelling assertion so a git read cannot quietly gain write semantics.

Diagnostics stay in the shape this repo already uses: a fake driver on `PATH` records argv, real
`git`/`jj` build the trees, and a missing prerequisite fails rather than skips.

## Teardown, deferred

Once the first jj test passes, decide whether teardown lands in this pass. The shape it would take
is already established: prove before delete (the dirty guard is ours, because `jj workspace
forget` does not refuse dirty work), `jj workspace forget` then remove the directory, git's
`remove --force` then `prune` from the main worktree. Note for the decision: `ctrl+space>n` does
not delete anything today, so teardown is a new capability, not a regression to fix.

## Prior art, and what not to repeat

The jj era is archived in `docs/archive/jj-era/`, added by `8cf9eb3` and reverted by `9acdd67`.
Reuse the wrapper shape (`.jj` as a directory, `main` as the base workspace), the
create/attach/switch modes, and the prove-before-delete rule. Do not repeat:

- **dojjo as the workspace tool** — it resolves its shared `.jj` dir from the *relative* contents
  of `<workspace>/.jj/repo` without resolving it against the workspace, so it fails in the wrapper
  layout after creating the workspace. The jj path is plain `jj workspace add --colocate`.
- **An unversioned fish function as a prerequisite** — the runbook had to warn that without
  `jws`/`jinit`/`jclone` every line answers `Unknown command`. That is why the four recipes now
  live here.
- **Translating hook tables per repo** — with worktrunk gone there is no hook file to translate.

## How this splits into work

Five children of `rex-config-826`, in dependency order — the plan's task list follows them:

1. detection (`{vcs, root, base}`, notices, the three states) with the shared fixture;
2. the git path without worktrunk: `project_for`, the tab wrapper, preflight, path handling;
3. the jj twin of the same verbs — **this is where the first jj test lands**, and where the
   teardown decision is taken;
4. `ginit`/`gclone` on plain git, and `jinit`/`jclone` written from the archived tests and spec for 0.47;
5. tests, README, the vendored fixtures, and `wt-list.json` retired.

## What is left to the builder

- **Where detection lives.** `init.lua` is ~1580 lines and holds the tab wrapper as a heredoc. A
  separate Lua module (`vcs.lua` beside `init.lua`) is the cleaner home for detection and name
  rules, but whether Rex's plugin loader picks up more than `init.lua` is the builder's call to
  check before splitting.
- **How the wrapper learns the path.** Two options: `project_for` computes it and hands it to the
  wrapper as an explicit argument (preferred — one computation, testable in Lua), or the wrapper
  recomputes it in bash (fewer moving parts, two implementations of the sanitize rule). Either
  way the path exists before creation.
- **The exact wording** of the colocation notice and the create-failure line; both name the step
  that failed and what happens next, in the house style.
- **jj workspace list template** and the parsing of `jj bookmark list --all-remotes -T 'json(self)'`
  into base rows — the record shape is verified, the presentation is the builder's.
- **Whether `jinit`/`jclone` seed anything at all** beyond the README and `.gitignore` they need.

## Acceptance criteria

- With no configuration anywhere, the flow works from a git wrapper, a linked git worktree, a
  plain git repo, a jj colocated wrapper, a jj workspace, and a non-colocated jj checkout:
  detection resolves `{vcs, root, base}` in one place and every other code path reads it.
- `wt` is gone from the code, the requirements and the docs; no repo needs `.config/wt.toml` or
  `.worktreeinclude`; `~/.config/worktrunk/config.toml` is no longer load-bearing.
- A create produces a branch **and** a checkout at the named directory in both VCSs, the path is
  known before creation (nothing parsed out of a tool's reply), and an existing name is attached
  rather than duplicated.
- In a jj checkout only jj mutates: fetch, workspace add, bookmark create. `git fetch` and
  `git worktree add` never run there; every git read carries `--no-optional-locks`.
- A non-colocated jj repo is converted once by `jj git colocation enable` with a one-line notice,
  and a second run is a no-op.
- `base` resolves by the contract's order, so a linked worktree is based on its primary checkout
  and never on itself; a bare primary (the bare wrapper) yields a main checkout at `<base>/main`, and
  a new directory is always the sibling of that main checkout.
- Name validation stays `git check-ref-format --branch` in both VCSs.
- All four recipes are versioned here, installed by the README's step, depend on no unversioned
  fish function, and are tested here.
- Base rows come from git refs or jj bookmarks respectively, with no "worktrunk's default" row.
- The gate policy is documented once: gates go through `mise run`, mise installs, and a repo
  adopts mise before its hook file is deleted.
- `test/fixtures/vcs-shapes.json` is the vendored contract at pin `3a046a7`, its sha256 is
  asserted, and all six shapes are built and checked against this repo's own detection.
- `bash test/run.sh` is green with jj and git both exercised; no test silently skips.
