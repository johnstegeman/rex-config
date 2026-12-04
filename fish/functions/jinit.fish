function jinit --description "Initialize a new jj wrapper from an empty remote: a bare root, main a colocated jj workspace, beads minted at the root (ginit's jj twin)"

  # usage: jinit <directory> <git-remote-uri>
  #   <directory>      created under the current directory
  #   <git-remote-uri> assumed to be a plain, EMPTY repo (e.g. git@github.com:you/pi-rex.git)
  #
  # The jj wrapper, the same shape jclone builds and the git twin ginit builds:
  # <dir>/.git is a BARE repo whose origin is the remote, and it is the wrapper's
  # one git store; <dir>/main is a git worktree of that store with the wrapper's
  # jj repo colocated in it, its workspace named `main`; and <dir>/.beads is the
  # beads database, MINTED here with `bd init` (jclone recovers one instead). The
  # caller is left in <dir>/main, as gclone and jclone leave them.
  #
  # The shape is gclone's, on purpose, and that is the reversal this header
  # records. The design of 2026-12-03
  # (docs/superpowers/specs/2026-12-03-vcs-agnostic-new-work-design.md) put a
  # colocated repo at the wrapper root, so jj's `default` workspace held the seed
  # there and the root was itself a working copy. That made the wrapper root a
  # SECOND working copy of a repo whose real checkout is main, and anything that
  # searches upward from inside main can bind to it -- a member package's
  # `vitest run -c ../../vitest.config.ts` loaded the root's copy and could not
  # find vitest, because the root has no node_modules. The design of 2026-12-04
  # (docs/superpowers/specs/2026-12-04-bare-root-jj-wrapper-design.md) removes the
  # duplicate rather than the symptom: the root is bare, nothing is checked out
  # there, and the parity argument of 2026-12-03 is now served by the git wrapper
  # itself -- both wrappers are one bare store with main beside it, so one derived
  # rule in the flow answers for both.
  #
  # Two consequences worth knowing, both of them deliberate:
  #
  #   * jj prints "Initialized a new colocated jj repo inside a Git worktree" (and
  #     a hint about `jj workspace add`) when the colocation below runs. It is
  #     cosmetic -- colocation inside a worktree is exactly what is wanted -- and
  #     filtering a tool's own warning out of an init's output is worse than
  #     printing it.
  #   * the wrapper's one jj repo lives at <dir>/main/.jj, because jj has no bare
  #     repository and a `.jj` at the root would mean a workspace at the root. So
  #     `git worktree remove main` (or a `git clean -xdf` inside main) takes the jj
  #     repo, and every sibling workspace's registration with it.
  #
  # Differences from jclone: there is no history to clone, so the first commit is a
  # SEED this recipe writes itself. The seed is plain git, made on an orphan
  # worktree because a worktree can only check out a branch that exists and an
  # empty repository has none; it is pushed as main by jj, after the colocated repo
  # exists, because in a jj wrapper the refs are jj's to write.
  #
  # Nothing sets the repository up: no hook file, no install, no dojjo, no jws.
  # The flow runs no setup of its own -- a repo that needs preparation declares it
  # in mise.toml, and mise runs it.
  #
  # Directories are entered with `builtin cd`, and the directory is made with
  # mkdir rather than `take`: fish's function namespace belongs to the USER, and on
  # this machine `cd` is a `ze` jumper -- `cd main` lands in whatever ze thinks you
  # meant (~/Projects/_pmm/pmm-iris/main, say), not the directory just created.
  #
  # Order matters: the seed commit must exist BEFORE `git worktree add main main`,
  # because a worktree is a checkout of a commit and an empty repository has none;
  # jj's push of that seed as main is what puts main on the remote before anything
  # tracks main@origin; and beads init runs from the wrapper root so the id prefix
  # is the repo name.

  if test (count $argv) -ne 2
    echo "usage: jinit <directory> <git-remote-uri>   (remote is assumed to be a plain, empty repo)" >&2
    return 1
  end

  set -l name $argv[1]
  set -l remote $argv[2]

  # Dolt remotes want the git+ssh form; normalize the ssh short form
  # (git@host:owner/repo.git -> git+ssh://git@host/owner/repo.git). Other forms
  # pass through unchanged.
  set -l dolt_remote (string replace -r '^git@([^:]+):(.*)$' 'git+ssh://git@$1/$2' $remote)

  mkdir -p $name
  or return 1
  builtin cd $name
  or return 1
  set -l wrapper (pwd)

  # refuse to nest inside another beads workspace: bd init would adopt the parent
  # database (re-initializing it under a new prefix) instead of creating a fresh
  # one here -- verified the hard way 2026-11-03
  set -l ancestor (dirname $wrapper)
  while test "$ancestor" != "/"
    # a REAL workspace (db or metadata) — ~/.beads holds only bd's global state
    # (formulas, machine-id) and must not trigger this
    if test -d "$ancestor/.beads/embeddeddolt"; or test -f "$ancestor/.beads/metadata.json"
      echo "jinit: refusing to run inside another beads workspace" >&2
      echo "  found: $ancestor/.beads — bd init would adopt that database" >&2
      echo "  run jinit from a directory whose ancestors have no .beads" >&2
      builtin cd ..
      rmdir $name 2>/dev/null
      return 1
    end
    set ancestor (dirname $ancestor)
  end

  # 1. one git store, bare, at the root, HEAD on main, origin pointed at the
  #    remote: nothing is checked out here, so nothing the remote tracks sits above
  #    main for an upward search to find
  git init --bare -b main .git
  or return 1
  git -C .git remote add origin $remote
  or return 1

  # 2. the seed, on an orphan worktree that is removed again (needs git >= 2.42):
  #    a worktree can only check out a branch that exists, and an empty repository
  #    has none. The branch is then promoted to main, so the commit main will hold
  #    is the seed and nothing else -- the wrapper directory (main/, .beads/) is
  #    never committed, because .beads/ is in the .gitignore this step writes.
  #
  #    The same seed ginit writes, step for step, and duplicated on purpose: each
  #    recipe is one file a person links into ~/.config/fish/functions on its own
  #    (the README's install step), so a shared helper would be a fifth file to
  #    install -- under a name that is not a command anybody types, in a namespace
  #    fish autoloads by filename. Two copies that say the same thing are cheaper
  #    to read than a helper neither recipe can be read without, and cheaper than
  #    an install step that can be missed. Change the seed here and change ginit's
  #    step 2 with it; ginit's copy carries the same note. jinit's own `or return
  #    1` guards are the only difference between the two.
  git worktree add --orphan -b chore/setup $wrapper/setup
  or return 1
  builtin cd setup
  or return 1
  printf '# %s\n' $name >README.md
  or return 1
  printf '%s\n' .env .beads/ >.gitignore
  or return 1
  git add -A
  or return 1
  git commit -qm "seed: README and gitignore"
  or return 1
  builtin cd $wrapper
  or return 1
  git worktree remove setup
  or return 1
  git branch main chore/setup
  or return 1
  git branch -d chore/setup
  or return 1

  # 3. main's worktree, in plain git and while there is no jj repo to corrupt: it
  #    is a checkout of the seed branch the step above made
  git worktree add main main
  or return 1

  # Be explicit about the directory the rest runs in: this function must not
  # depend on shell integration, and the path is absolute so it holds from
  # wherever the caller's shell was.
  builtin cd $wrapper/main
  or return 1

  # 4. ... then the colocated jj repo on top of it, in the worktree that is now the
  #    one place work happens. Colocation is what keeps `git status` working there;
  #    `jj git init --git-repo ../.git` alone would back main with the root's store
  #    and leave plain git refusing to run inside it.
  jj git init --colocate
  or return 1

  # jj names its first workspace `default`; this checkout is main, and
  # `jj workspace list` should read like `git worktree list`
  jj workspace rename main
  or return 1

  # the seed reaches the remote through jj, because in a jj wrapper the refs are
  # jj's to write. jj only moves a bookmark a fetch can see as tracked, so the
  # branch the flow creates from has to be tracked before anything fetches.
  jj git push --bookmark main
  or return 1
  # ... and tracking is jj's to set as well. jj 0.47 already tracks main@origin as
  # part of the push, so this answers "Remote bookmark already tracked / Nothing
  # changed" and exits 0; it stays because tracking is what a later fetch needs,
  # and a jj that does not track on push would otherwise leave the branch the
  # flow creates from invisible to one.
  jj bookmark track main@origin
  or return 1

  # ... and plain git gets the upstream wiring the other three recipes leave: a
  # `git pull` or `git push` inside main should do the obvious thing without the
  # person naming the branch first (ginit does it with `git push -u`, gclone and
  # jclone with --set-upstream-to). It has to sit HERE, after jj's push above: in a
  # jj wrapper the refs are jj's to write, so refs/remotes/origin/main does not
  # exist on this side until that push has made it -- and what this step writes is
  # branch CONFIG (branch.main.remote/merge), not a ref, so no jj rule forbids it.
  git branch --set-upstream-to=origin/main main
  or return 1

  # 5. beads at the wrapper root: fresh db (prefix = repo name), dolt remote on
  #    the gh repo, initial dolt push. bd init also derives
  #    .beads/config.yaml sync.remote from git origin automatically.
  builtin cd $wrapper
  or return 1
  bd init --skip-hooks --skip-agents
  or return 1
  # belt and suspenders: verify the db landed HERE before any remote/push step
  if not test -d "$wrapper/.beads/embeddeddolt"
    echo "jinit: bd init did not create $wrapper/.beads — a parent workspace was" >&2
    echo "  adopted. Nothing was pushed; investigate before re-running." >&2
    return 1
  end
  chmod 700 .beads
  or return 1
  # --allow-git-origin: the dolt remote deliberately matches git origin — the
  # monorepo layout (dolt data lives in the same repo as the code, under
  # refs/dolt/data on the gh repo)
  bd dolt remote add origin $dolt_remote --allow-git-origin
  or return 1
  bd dolt push
  or return 1

  # the bare root is a directory where every tool refuses (jj says no repo, git
  # says bare), so the recipe ends in the checkout work happens in, as gclone and
  # jclone do.
  builtin cd $wrapper/main
  or return 1

  echo ""
  echo "jinit: $wrapper is ready"
  echo "  jj workspace: main at $wrapper/main, beside the bare $wrapper/.git"
  echo "  git remote:   $remote (seed pushed as main, main@origin tracked)"
  echo "  dolt remote:  $dolt_remote (initial bd dolt push done)"
  # the caller is already in main -- this function's own `builtin cd` above put them
  # there -- so the pointer is at the WORK, not at a cd: `cd $name/main` would name
  # a path that does not exist from inside main (that line is ginit's, whose recipe
  # stops at the root).
  echo "next: new work from here — ctrl+space>n in Rex, or plain jj:"
  echo "      jj workspace add --colocate --name <dir> ../<dir> -r main"
  echo "      each repo has its own beads db (dolt remote = its gh repo);"
  echo "      fresh clones recover issues via 'bd bootstrap' (jclone flow)"

  rex window rename main
end
