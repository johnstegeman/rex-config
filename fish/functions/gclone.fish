function gclone --description "Clone an existing repo into the wrapper layout: bare .git at the wrapper, main made by plain git, beads recovered by bd bootstrap"

  # usage: gclone <git-remote-uri> <directory>
  #
  # The wrapper layout: <dir>/.git is a BARE repo whose origin is the remote,
  # <dir>/main is main's worktree, made beside it with `git worktree add main
  # main`, and <dir>/.beads is the beads database, RECOVERED from origin's
  # refs/dolt/data by bd bootstrap (not minted: the issues come with it).
  #
  # Nothing sets the repository up: no hook file, no file copy, no install.
  # The flow runs no setup of its own -- a repo that needs preparation declares it
  # in mise.toml, and mise runs it.
  #
  # Differences from ginit: the repo has history (no orphan seed needed) and
  # nothing is seeded at all -- the files come from the clone.
  #
  # Directories are entered with `builtin cd`, and the directory is made with
  # mkdir rather than `take`: fish's function namespace belongs to the USER, and on
  # this machine `cd` is a `ze` jumper -- `cd main` lands in whatever ze thinks you
  # meant (~/Projects/_pmm/pmm-iris/main, say), not the sibling directory.
  #
  # The directory is the recipe's to fill, exactly as it is jclone's: mkdir makes
  # it when it is not there, and one that already holds something is refused.
  # `git clone --bare` accepts a NON-empty directory and says nothing, so nothing
  # below would notice -- the recipe would build a wrapper around whatever was
  # already there, files and all. A target that is a FILE is refused by the same
  # guard, before mkdir: `mkdir -p` fails on it with words about mkdir, and a
  # person who mistyped a file name for a directory should read what this function
  # has to say instead. The two twins carry one guard because they take the same
  # line from the same person.

  if test (count $argv) -ne 2
    echo "usage: gclone <git-remote-uri> <directory>" >&2
    return 1
  end

  # Asked here, beside the usage refusal and before mkdir or any cd, so a refused
  # run creates nothing and moves nobody. jclone's guard, word for word: the two
  # recipes fill a directory the same way, and refuse one the same way.
  if test -e $argv[2]; and not test -d $argv[2]
    echo "gclone: $argv[2] already holds a file, not a directory; clone into a new directory" >&2
    return 1
  end
  #
  # `--` before the directory in every command that takes options and could read a
  # name like `-x` as one: the target is a path a person typed, and a directory
  # called -x is a directory.
  if test -d $argv[2]; and test (count (command ls -A -- $argv[2])) -gt 0
    echo "gclone: $argv[2] already holds files; clone into a new directory" >&2
    return 1
  end

  mkdir -p -- $argv[2]
  or return 1
  builtin cd -- $argv[2]
  or return 1

  set -l wrapper (pwd)

  git clone --bare $argv[1] .git
  or return 1

  git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'

  git fetch origin
  or return 1

  git remote set-head origin --auto
  or return 1

  # a worktree to run bd bootstrap in. Bootstrap recovers the database from the
  # remote's refs/dolt/data and leaves it at the WRAPPER root (bd detects the
  # repository root above the worktree), with metadata.json and a config.yaml
  # whose sync.remote is this repo's git origin — which is also what puts the
  # dolt remote in place.
  git worktree add -b chore/setup setup
  or return 1

  builtin cd setup
  bd bootstrap --yes
  or return 1
  builtin cd ..

  chmod 700 .beads

  git worktree remove setup
  or return 1
  git branch -d chore/setup

  # main already exists as a branch from the bare clone -- plain git makes its
  # worktree, inside the wrapper, exactly as ginit does.
  git worktree add main main
  or return 1

  # Be explicit about the directory the rest runs in: this function must not
  # depend on shell integration, and the path is absolute so it holds from
  # wherever the caller's shell was.
  builtin cd $wrapper/main
  or return 1

  git branch --set-upstream-to=origin/main main
  or return 1

  rex window rename main
end
