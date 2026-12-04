function jclone --description "Clone an existing repo into the jj wrapper shape: a bare root, main a colocated jj workspace, beads recovered by bd bootstrap (gclone's jj twin)"

  # usage: jclone <git-remote-uri> <directory>
  #
  # The jj wrapper: <dir>/.git is a BARE repo whose origin is the remote, and it
  # is the wrapper's one git store; <dir>/main is a git worktree of that store
  # with the wrapper's jj repo colocated in it, its workspace named `main`; and
  # <dir>/.beads is the beads database, RECOVERED from origin's refs/dolt/data by
  # bd bootstrap (not minted: the issues come with it). The caller is left in
  # <dir>/main, as gclone leaves them.
  #
  # The shape is gclone's, on purpose, and that is the reversal this header
  # records. The design of 2026-12-03
  # (docs/superpowers/specs/2026-12-03-vcs-agnostic-new-work-design.md) put a
  # colocated repo at the wrapper root, so `git clone` left the repo's files there
  # and jj's `default` workspace held them. That made the wrapper root a SECOND
  # working copy of a repo whose real checkout is main, and anything that searches
  # upward from inside main can bind to it: a member package's
  # `vitest run -c ../../vitest.config.ts` loaded the root's vitest.config.ts and
  # then could not find vitest, because the root has no node_modules. The design
  # of 2026-12-04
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
  #     filtering a tool's own warning out of a clone's output is worse than
  #     printing it.
  #   * the wrapper's one jj repo lives at <dir>/main/.jj, because jj has no bare
  #     repository and a `.jj` at the root would mean a workspace at the root. So
  #     `git worktree remove main` (or a `git clean -xdf` inside main) takes the jj
  #     repo, and every sibling workspace's registration with it.
  #
  # Nothing sets the repository up: no hook file, no install, no dojjo, no jws.
  # The flow runs no setup of its own -- a repo that needs preparation declares it
  # in mise.toml, and mise runs it.
  #
  # Differences from jinit: the repo has history (no seed to write) and nothing is
  # seeded at all -- the files come from the clone.
  #
  # The remote is assumed to have a `main` branch, the way gclone's does: main is
  # the worktree this builds and the branch the flow creates from. A repo whose
  # default branch is somewhere else stops once the bare clone and its own config
  # and fetch are done, and well before the setup worktree and any bootstrap: the
  # message is this function's own, and what it leaves is a directory holding a
  # bare .git and nothing else -- not a half-built wrapper to clean up by hand.
  #
  # The directory is the recipe's to fill: mkdir makes it when it is not there, and
  # one that already holds something is refused. `git clone --bare` accepts a
  # non-empty directory and says nothing, so nothing below would notice -- the
  # recipe would build a wrapper around whatever was already there, files and all.
  # A target that is a FILE is refused by the same guard, before mkdir: `mkdir -p`
  # fails on it with words about mkdir, and a person who mistyped a file name for
  # a directory should read what this function has to say instead.
  #
  # Directories are entered with `builtin cd`, and the directory is made with
  # mkdir rather than `take`: fish's function namespace belongs to the USER, and on
  # this machine `cd` is a `ze` jumper -- `cd main` lands in whatever ze thinks you
  # meant (~/Projects/_pmm/pmm-iris/main, say), not the sibling directory.

  if test (count $argv) -ne 2
    echo "usage: jclone <git-remote-uri> <directory>" >&2
    return 1
  end

  # A target that is a FILE is refused by this function's own words rather than by
  # mkdir's: `mkdir -p` fails on a path that already holds a file, and the person
  # who mistyped a file name for a directory gets one line that says what to do.
  # Asked here, with the refusal below, so a refused run creates nothing and moves
  # nobody.
  if test -e $argv[2]; and not test -d $argv[2]
    echo "jclone: $argv[2] already holds a file, not a directory; clone into a new directory" >&2
    return 1
  end
  # A directory that already holds something is not one this recipe fills: it
  # builds a wrapper around whatever is there, and `git clone --bare` would accept
  # it and say nothing. Asked before mkdir and before any cd, so a refusal creates
  # nothing and leaves the caller's shell where it was.
  #
  # `--` before the directory in every command that takes options and could read a
  # name like `-x` as one: the target is a path a person typed, and a directory
  # called -x is a directory.
  if test -d $argv[2]; and test (count (command ls -A -- $argv[2])) -gt 0
    echo "jclone: $argv[2] already holds files; clone into a new directory" >&2
    return 1
  end

  mkdir -p -- $argv[2]
  or return 1
  builtin cd -- $argv[2]
  or return 1

  set -l wrapper (pwd)

  # one git store, bare, at the root: nothing is checked out here, so nothing the
  # remote tracks sits above main for an upward search to find
  git clone --bare $argv[1] .git
  or return 1

  git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  or return 1

  git fetch origin
  or return 1

  # the branch everything below hangs off is main, so a remote without one is
  # refused HERE -- before the setup worktree and before any bootstrap, so there
  # is nothing to undo. A bare clone copies the remote's branches to refs/heads,
  # so this asks the same ref `git worktree add main main` will need.
  git rev-parse --verify --quiet refs/heads/main >/dev/null
  or begin
    echo "jclone: the remote has no main branch" >&2
    return 1
  end

  git remote set-head origin --auto
  or return 1

  # a throwaway worktree to bootstrap in: a bare root cannot be bootstrapped in
  # place. Bootstrap recovers the database from the remote's refs/dolt/data and
  # leaves it at the WRAPPER root (bd detects the repository root above the
  # worktree), with metadata.json and a config.yaml whose sync.remote is this
  # repo's git origin -- which is also what puts the dolt remote in place.
  git worktree add -b chore/setup setup
  or return 1

  builtin cd setup
  or return 1
  bd bootstrap --yes
  or return 1
  builtin cd $wrapper
  or return 1

  chmod 700 .beads
  or return 1

  git worktree remove setup
  or return 1
  git branch -d chore/setup
  or return 1

  # main's worktree first, in plain git and before there is any jj repo to
  # corrupt: it is a checkout of the branch the bare clone brought
  git worktree add main main
  or return 1

  # Be explicit about the directory the rest runs in: this function must not
  # depend on shell integration, and the path is absolute so it holds from
  # wherever the caller's shell was.
  builtin cd $wrapper/main
  or return 1

  # wired to the remote's branch while this is still plain git, exactly as gclone
  # leaves main -- so `git pull` and `git push` in here do the obvious thing. jj's
  # own tracking of main@origin, set below, is a separate thing.
  git branch --set-upstream-to=origin/main main
  or return 1

  # ... then the colocated jj repo on top of it, in the worktree that is now the
  # one place work happens. Colocation is what keeps `git status` working there;
  # `jj git init --git-repo` alone would back main with the root's store and
  # leave plain git refusing to run inside it.
  jj git init --colocate
  or return 1

  # jj names its first workspace `default`; this checkout is main, and
  # `jj workspace list` should read like `git worktree list`
  jj workspace rename main
  or return 1

  # jj only moves a bookmark a fetch can see as tracked, so the branch the flow
  # creates from has to be tracked before anything fetches -- jj imports the bare
  # clone's main as main@origin, but not the tracking of it.
  jj bookmark track main@origin
  or return 1

  rex window rename main
end
